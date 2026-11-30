// place-suggest: Google's own suggestions for the "Where should I search?"
// sheet (TASK-009a), and the spot of the one the guest picks. Pure logic here;
// index.ts only wires in env vars and fetch.
//
// Rules (AGENTS.md): every word shown comes from Google Places; the Places
// key never leaves the server; nothing is stored, and what the guest types is
// never logged. Same access rule as the other functions: callers send a
// publishable key, checked in code because verify_jwt is off.
//
// Two modes, one Autocomplete session per place typed. Google's session
// pricing (checked 2026-11-29): when the session ends with a Place Details
// call for Essentials fields, as here, its first 12 suggestion requests are
// billed one by one (10,000 a month are free) and later ones are not; an
// abandoned session is billed per request. So the app keeps its requests few,
// and the day's ceiling keeps the month inside the free allowance.
//   suggest  { input, sessionToken, near? }   -> up to five suggestions
//   resolve  { mode: "resolve", placeId, sessionToken } -> its coordinates and address

import { parsePublishableKeys } from "../places-search/logic.ts";
import { cleanText, PLACE_ID } from "../place-details/logic.ts";
import { enforce, PICKS_LEAVE, type Quota } from "../_shared/quota.ts";

export type Env = {
  placesKey: string | undefined;
  publishableKeys: string | undefined;
  /** Rate limits (_shared/quota.ts). Without one, nothing upstream is called. */
  quota?: Quota;
};

type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

export const AUTOCOMPLETE_URL = "https://places.googleapis.com/v1/places:autocomplete";
/** Google's session tokens: URL- and filename-safe; the app sends a version 4 UUID. */
export const SESSION_TOKEN = /^[A-Za-z0-9_-]{16,64}$/;
export const MIN_INPUT = 3;
export const MAX_INPUT = 120;
export const MAX_SUGGESTIONS = 5;
/** Only what the sheet shows, so the answer carries nothing else. */
export const SUGGEST_FIELDS = "suggestions.placePrediction.placeId,suggestions.placePrediction.structuredFormat";
/** Location and address only: Place Details Essentials, the lowest-priced kind. */
export const RESOLVE_FIELDS = "location,formattedAddress";
/** Suggestions lean towards places within this distance of the search area. */
const BIAS_RADIUS_M = 50_000;
const UPSTREAM_TIMEOUT_MS = 4000;

export type Suggestion = { placeId: string; title: string; subtitle: string | null };

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

/**
 * Where the search is now, rounded to one decimal place (about 10 km), or
 * null. Google gets only this rough spot, to put nearby suggestions first.
 */
export function roughSpot(near: unknown): { latitude: number; longitude: number } | null {
  const n = near as { latitude?: unknown; longitude?: unknown } | null | undefined;
  const lat = n?.latitude;
  const lng = n?.longitude;
  if (typeof lat !== "number" || typeof lng !== "number" || !Number.isFinite(lat) || !Number.isFinite(lng)) return null;
  if (Math.abs(lat) > 90 || Math.abs(lng) > 180) return null;
  return { latitude: Math.round(lat * 10) / 10, longitude: Math.round(lng * 10) / 10 };
}

/** Google's answer as the sheet's rows: only well-formed place suggestions, five at most. */
export function mapSuggestions(data: unknown): Suggestion[] {
  const list = (data as { suggestions?: unknown })?.suggestions;
  if (!Array.isArray(list)) return [];
  const out: Suggestion[] = [];
  for (const s of list) {
    const p = (s as { placePrediction?: Record<string, unknown> })?.placePrediction;
    const placeId = p?.placeId;
    const format = p?.structuredFormat as { mainText?: { text?: unknown }; secondaryText?: { text?: unknown } } | undefined;
    const title = cleanText(format?.mainText?.text, 100);
    if (typeof placeId !== "string" || !PLACE_ID.test(placeId) || !title) continue;
    if (out.some((o) => o.placeId === placeId)) continue;
    out.push({ placeId, title, subtitle: cleanText(format?.secondaryText?.text, 150) });
    if (out.length === MAX_SUGGESTIONS) break;
  }
  return out;
}

export async function handle(req: Request, env: Env, fetchFn: FetchFn): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "Use POST." });

  const apikey = req.headers.get("apikey");
  if (!apikey || !parsePublishableKeys(env.publishableKeys).includes(apikey)) return json(401, { error: "Unauthorized." });

  if (!env.placesKey) {
    console.error("place-suggest: GOOGLE_MAPS_API_KEY is not set");
    return json(500, { error: "Suggestions are not configured." });
  }

  let body: Record<string, unknown>;
  try {
    const parsed: unknown = await req.json();
    if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) throw new Error("not an object");
    body = parsed as Record<string, unknown>;
  } catch {
    return json(400, { error: "Body must be a JSON object." });
  }
  const sessionToken = body.sessionToken;
  if (typeof sessionToken !== "string" || !SESSION_TOKEN.test(sessionToken)) {
    return json(400, { error: "sessionToken must be a session token." });
  }

  if (body.mode === "resolve") return resolve(req, env, fetchFn, body.placeId, sessionToken);

  const input = typeof body.input === "string" ? body.input.trim() : "";
  if (input.length < MIN_INPUT || input.length > MAX_INPUT) {
    return json(400, { error: `input must be ${MIN_INPUT} to ${MAX_INPUT} characters.` });
  }
  const spot = roughSpot(body.near);

  // Rate limits (_shared/quota.ts), just before the Google call.
  const refused = await enforce(env.quota, req, "place-suggest", { daily: { "places.autocomplete": 1 } });
  if (refused) return refused;

  let upstream: Response;
  try {
    upstream = await fetchFn(AUTOCOMPLETE_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Goog-Api-Key": env.placesKey, "X-Goog-FieldMask": SUGGEST_FIELDS },
      body: JSON.stringify({
        input,
        sessionToken,
        ...(spot ? { locationBias: { circle: { center: spot, radius: BIAS_RADIUS_M } } } : {}),
      }),
      signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
      redirect: "error",
    });
  } catch (e) {
    // Never what was typed: only the kind of failure.
    console.error("place-suggest: upstream request failed", (e as Error)?.name);
    return json(502, { error: "Suggestions unavailable." });
  }
  if (!upstream.ok) {
    console.error("place-suggest: upstream status", upstream.status);
    return json(502, { error: "Suggestions unavailable." });
  }
  let data: unknown;
  try {
    data = await upstream.json();
  } catch {
    return json(502, { error: "Suggestions unavailable." });
  }
  return json(200, { suggestions: mapSuggestions(data) });
}

/** The picked suggestion's spot. This call also ends the Autocomplete session. */
async function resolve(req: Request, env: Env, fetchFn: FetchFn, placeId: unknown, sessionToken: string): Promise<Response> {
  if (typeof placeId !== "string" || !PLACE_ID.test(placeId)) {
    return json(400, { error: "placeId must be a Places place ID." });
  }

  // Rate limits, just before the Google call. It is a Place Details call, so
  // it counts against that day's ceiling. Two things keep address picks from
  // using up what restaurant cards need: a smaller ceiling of their own, and
  // the last calls of the day's Place Details ceiling, which a pick may not
  // take. Both counts or neither (the ceilings in one check are all or nothing).
  const refused = await enforce(env.quota, req, "place-suggest", {
    daily: { "places.pick": 1, "places.getPlace": 1 },
    leave: { "places.getPlace": PICKS_LEAVE },
  });
  if (refused) return refused;

  let upstream: Response;
  try {
    upstream = await fetchFn(`https://places.googleapis.com/v1/places/${placeId}?sessionToken=${sessionToken}`, {
      method: "GET",
      headers: { "X-Goog-Api-Key": env.placesKey!, "X-Goog-FieldMask": RESOLVE_FIELDS },
      signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
      redirect: "error",
    });
  } catch (e) {
    console.error("place-suggest: resolve request failed", (e as Error)?.name);
    return json(502, { error: "Place unavailable." });
  }
  if (upstream.status === 404) return json(404, { error: "Place not found." });
  if (!upstream.ok) {
    // Status only: never the place ID or Google's body.
    console.error("place-suggest: resolve status", upstream.status);
    return json(502, { error: "Place unavailable." });
  }
  let data: unknown;
  try {
    data = await upstream.json();
  } catch {
    return json(502, { error: "Place unavailable." });
  }
  const loc = (data as { location?: { latitude?: unknown; longitude?: unknown } })?.location;
  const lat = loc?.latitude;
  const lng = loc?.longitude;
  if (typeof lat !== "number" || typeof lng !== "number" || !Number.isFinite(lat) || !Number.isFinite(lng) ||
    Math.abs(lat) > 90 || Math.abs(lng) > 180) {
    console.error("place-suggest: resolve answer without a location");
    return json(502, { error: "Place unavailable." });
  }
  return json(200, {
    latitude: lat,
    longitude: lng,
    address: cleanText((data as { formattedAddress?: unknown })?.formattedAddress, 200),
  });
}
