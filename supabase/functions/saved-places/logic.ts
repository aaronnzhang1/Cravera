// saved-places: fresh basics for the Saved hub list (TASK-004).
//
// Saved rows hold only place IDs (Google's terms don't allow storing names or
// addresses), so the list asks here each time it opens. The caller sends no
// place IDs: the function reads the caller's own saved rows with their access
// token, so RLS decides which places are looked up, and only signed-in people
// with saved places can spend Places quota. One Place Details request per
// place with a small field mask (Google's Pro tier: name, address, location,
// address parts, the type's display name, and photo references, which are in
// the free "IDs Only" tier, so the request stays Pro), at most 50, within a deadline shorter than the app's
// timeout; full details load only when a place is tapped (place-details).

import { hoursOf, parsePublishableKeys } from "../places-search/logic.ts";
import { cleanText, type DetailPhoto, mapPhotos, PLACE_ID } from "../place-details/logic.ts";
import { bearer } from "../delete-account/logic.ts";
import { enforce, type Quota } from "../_shared/quota.ts";

export const MAX_PLACES = 50;
// No hours or price level: either would make every lookup Enterprise (TASK-011 PR 2's plan).
export const FIELD_MASK = "id,displayName,formattedAddress,location,addressComponents,primaryTypeDisplayName,photos";
// "Open now from your list" (TASK-011 PR 3): at most this many places, the
// app's 3 nearest Want to go places. Hours and price level are Google's
// Enterprise tier, so each lookup costs more than a basics one.
export const MAX_HOURS_PLACES = 3;
export const HOURS_FIELD_MASK =
  "id,currentOpeningHours.openNow,currentOpeningHours.nextCloseTime,currentOpeningHours.weekdayDescriptions,currentOpeningHours.periods,utcOffsetMinutes,timeZone,priceLevel";
const PRICE_LEVELS: Record<string, string> = {
  PRICE_LEVEL_FREE: "Free",
  PRICE_LEVEL_INEXPENSIVE: "$",
  PRICE_LEVEL_MODERATE: "$$",
  PRICE_LEVEL_EXPENSIVE: "$$$",
  PRICE_LEVEL_VERY_EXPENSIVE: "$$$$",
};
const UPSTREAM_TIMEOUT_MS = 8000;
/** The whole answer, under the app's 15 s timeout: unfinished places come back unavailable. */
export const DEADLINE_MS = 10_000;
/** At most this many Google requests at once. */
const CONCURRENCY = 6;

export type Env = {
  supabaseUrl: string | undefined;
  placesKey: string | undefined;
  publishableKeys: string | undefined;
  /** Rate limits (_shared/quota.ts). Without one, nothing upstream is called. */
  quota?: Quota;
};
type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

export type Basics =
  | {
    placeId: string;
    name: string;
    address: string | null;
    city: string | null;
    latitude: number | null;
    longitude: number | null;
    /** Google's display name of the place's main type, e.g. "Thai Restaurant". */
    cuisine: string | null;
    /** The first photo with its authors (the image itself comes from place-photo). */
    photo: DetailPhoto | null;
  }
  | { placeId: string; error: "not_found" | "unavailable" };

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

/** The city for grouping: locality, else postal town, else the county-level area. */
export function cityOf(components: unknown): string | null {
  if (!Array.isArray(components)) return null;
  for (const type of ["locality", "postal_town", "administrative_area_level_2"]) {
    const c = components.find((x) => Array.isArray(x?.types) && x.types.includes(type));
    const name = cleanText(c?.longText, 80);
    if (name) return name;
  }
  return null;
}

export function mapBasics(data: unknown, placeId: string): Basics {
  const d = (data ?? {}) as Record<string, unknown>;
  const name = cleanText((d.displayName as { text?: unknown })?.text, 120);
  if (!name) return { placeId, error: "unavailable" };
  const loc = d.location as { latitude?: unknown; longitude?: unknown } | undefined;
  const lat = typeof loc?.latitude === "number" && Math.abs(loc.latitude) <= 90 ? loc.latitude : null;
  const lng = typeof loc?.longitude === "number" && Math.abs(loc.longitude) <= 180 ? loc.longitude : null;
  return {
    placeId,
    name,
    address: cleanText(d.formattedAddress, 200),
    city: cityOf(d.addressComponents),
    latitude: lat !== null && lng !== null ? lat : null,
    longitude: lat !== null && lng !== null ? lng : null,
    cuisine: cleanText((d.primaryTypeDisplayName as { text?: unknown })?.text, 60),
    photo: mapPhotos(d.photos, 1)[0] ?? null,
  };
}

export type Hours =
  | {
    placeId: string;
    /** Google's word; null when it gave none. */
    openNow: boolean | null;
    priceLevel: string | null;
  } & ReturnType<typeof hoursOf>
  | { placeId: string; error: "not_found" | "unavailable" };

export function mapHours(data: unknown, placeId: string, now: number): Hours {
  const d = (data ?? {}) as Record<string, unknown>;
  const hours = d.currentOpeningHours as { openNow?: unknown; nextCloseTime?: unknown } | undefined;
  const open = hours?.openNow;
  // Google said open, but its own closing time has passed by now (the answer
  // crossed closing): closed, never "open" with no closing time to drop it.
  const closing = typeof hours?.nextCloseTime === "string" ? Date.parse(hours.nextCloseTime) : NaN;
  const closedSince = open === true && Number.isFinite(closing) && closing <= now;
  return {
    placeId,
    openNow: typeof open === "boolean" ? (closedSince ? false : open) : null,
    priceLevel: PRICE_LEVELS[d.priceLevel as string] ?? null,
    ...hoursOf(d, now),
  };
}

async function one(placeId: string, key: string, fetchFn: FetchFn, signal: AbortSignal): Promise<Basics> {
  const res = await lookup(placeId, key, FIELD_MASK, fetchFn, signal);
  return "error" in res ? { placeId, error: res.error } : mapBasics(res.data, placeId);
}

async function oneHours(placeId: string, key: string, fetchFn: FetchFn, signal: AbortSignal): Promise<Hours> {
  const res = await lookup(placeId, key, HOURS_FIELD_MASK, fetchFn, signal);
  return "error" in res ? { placeId, error: res.error } : mapHours(res.data, placeId, Date.now());
}

/** One Place Details request with [mask]; the answer, or why there is none. */
async function lookup(
  placeId: string,
  key: string,
  mask: string,
  fetchFn: FetchFn,
  signal: AbortSignal,
): Promise<{ data: unknown } | { error: "not_found" | "unavailable" }> {
  try {
    const res = await fetchFn(`https://places.googleapis.com/v1/places/${placeId}`, {
      method: "GET",
      headers: { "X-Goog-Api-Key": key, "X-Goog-FieldMask": mask },
      signal: AbortSignal.any([AbortSignal.timeout(UPSTREAM_TIMEOUT_MS), signal]),
      redirect: "error",
    });
    if (res.status === 404) return { error: "not_found" };
    if (!res.ok) {
      console.error("saved-places: upstream status", res.status);
      return { error: "unavailable" };
    }
    return { data: await res.json() };
  } catch (e) {
    console.error("saved-places: upstream request failed", (e as Error)?.name);
    return { error: "unavailable" };
  }
}

/** The largest body read; the hours request is far smaller. */
export const MAX_BODY_BYTES = 2000;

/**
 * The body as text, read with a byte cap and a time limit: it stops (and
 * cancels the upload) as soon as either is reached, so a large or slow body
 * holds no memory or time. An empty body is "".
 */
export async function readCapped(req: Request, maxBytes: number, timeoutMs: number): Promise<string | "too_large" | "timeout"> {
  const reader = req.body?.getReader();
  if (!reader) return "";
  const chunks: Uint8Array[] = [];
  let total = 0;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<"timeout">((resolve) => {
    timer = setTimeout(() => resolve("timeout"), Math.max(0, timeoutMs));
  });
  try {
    while (true) {
      const next = await Promise.race([reader.read(), late]);
      if (next === "timeout") {
        reader.cancel().catch(() => {});
        return "timeout";
      }
      if (next.done) break;
      total += next.value.byteLength;
      if (total > maxBytes) {
        reader.cancel().catch(() => {});
        return "too_large";
      }
      chunks.push(next.value);
    }
  } finally {
    clearTimeout(timer);
  }
  const all = new Uint8Array(total);
  let at = 0;
  for (const c of chunks) {
    all.set(c, at);
    at += c.byteLength;
  }
  return new TextDecoder().decode(all);
}

/**
 * The hours request's place IDs: 1 to MAX_HOURS_PLACES distinct valid IDs, or
 * null. Whether they are the caller's own is checked against their rows.
 */
export function hoursRequest(body: unknown): string[] | null {
  const ids = (body as { hours?: unknown } | null)?.hours;
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > MAX_HOURS_PLACES) return null;
  if (!ids.every((id) => typeof id === "string" && PLACE_ID.test(id))) return null;
  return new Set(ids).size === ids.length ? ids as string[] : null;
}

/** The caller's own saved place IDs, newest first, read with their token (RLS). */
async function ownPlaceIds(base: string, apikey: string, token: string, fetchFn: FetchFn, timeoutMs: number): Promise<string[] | "unauthorized" | null> {
  try {
    const res = await fetchFn(`${base}/rest/v1/saved_places?select=place_id&order=created_at.desc&limit=${MAX_PLACES}`, {
      method: "GET",
      headers: { apikey, Authorization: `Bearer ${token}`, Accept: "application/json" },
      signal: AbortSignal.timeout(Math.max(1, Math.min(UPSTREAM_TIMEOUT_MS, timeoutMs))),
      redirect: "error",
    });
    if (res.status === 401 || res.status === 403) return "unauthorized";
    if (!res.ok) {
      console.error("saved-places: rows status", res.status);
      return null;
    }
    const rows = await res.json();
    if (!Array.isArray(rows)) return null;
    return [...new Set(rows.map((r) => r?.place_id).filter((id): id is string => typeof id === "string" && PLACE_ID.test(id)))];
  } catch (e) {
    console.error("saved-places: rows request failed", (e as Error)?.name);
    return null;
  }
}

export async function handle(req: Request, env: Env, fetchFn: FetchFn, deadlineMs = DEADLINE_MS): Promise<Response> {
  // One deadline for the whole request, database read included.
  const started = Date.now();
  const left = () => deadlineMs - (Date.now() - started);
  if (req.method !== "POST") return json(405, { error: "Use POST." });
  const apikey = req.headers.get("apikey");
  if (!apikey || !parsePublishableKeys(env.publishableKeys).includes(apikey)) return json(401, { error: "Unauthorized." });
  const token = bearer(req);
  if (!token) return json(401, { error: "Sign in first." });
  if (!env.placesKey || !env.supabaseUrl) {
    console.error("saved-places: GOOGLE_MAPS_API_KEY or SUPABASE_URL is not set");
    return json(500, { error: "Saved places are not configured." });
  }
  // An empty body (older apps) is the list; {"hours": [...]} asks for hours.
  // Read with a byte cap and the request's own deadline, before the
  // caller's token is checked against the database.
  let body: unknown = {};
  const text = await readCapped(req, MAX_BODY_BYTES, left());
  if (text === "too_large") return json(413, { error: "Request too large." });
  if (text === "timeout") return json(408, { error: "The request took too long." });
  try {
    if (text.trim()) body = JSON.parse(text);
  } catch {
    return json(400, { error: "Body must be valid JSON." });
  }
  const asked = (body as { hours?: unknown } | null)?.hours !== undefined;
  const wanted = asked ? hoursRequest(body) : null;
  if (asked && wanted === null) return json(400, { error: `hours must be 1 to ${MAX_HOURS_PLACES} distinct place IDs.` });

  const ids = await ownPlaceIds(env.supabaseUrl.replace(/\/+$/, ""), apikey, token, fetchFn, left());
  if (ids === "unauthorized") return json(401, { error: "Sign in again." });
  if (ids === null) return json(502, { error: "Couldn't read your saved places." });
  if (wanted !== null) {
    // Client-supplied IDs grant nothing: every one must be the caller's own
    // saved place (their rows, read with their token), or nothing is looked up.
    const own = new Set(ids);
    if (!wanted.every((id) => own.has(id))) return json(403, { error: "Hours are only for your own saved places." });
    return lookUpAll(req, env, fetchFn, wanted, left, oneHours, "hours");
  }
  return lookUpAll(req, env, fetchFn, ids, left, one, "places");
}

/**
 * Looks up [ids] with [lookupOne], a few at a time, each counted just before
 * it starts, within the deadline: places it couldn't finish come back
 * unavailable. Answers `{ [key]: [...] }`.
 */
async function lookUpAll<T extends { placeId: string }>(
  req: Request,
  env: Env,
  fetchFn: FetchFn,
  ids: string[],
  left: () => number,
  lookupOne: (placeId: string, key: string, fetchFn: FetchFn, signal: AbortSignal) => Promise<T>,
  key: "places" | "hours",
): Promise<Response> {

  const out: (T | { placeId: string; error: "unavailable" })[] = ids.map((placeId) => ({ placeId, error: "unavailable" as const }));
  const stop = new AbortController();
  let next = 0;
  // Rate limits (_shared/quota.ts), one lookup at a time, just before it is
  // made: the caller's own limit and the day's Place Details ceiling. A list
  // is never charged for lookups the deadline stops it from starting. After
  // the first refusal no more are started.
  let refusal: Response | null = null;
  let counted = 0;
  const worker = async () => {
    // No time left (the clock, not only the timer below, which may not have
    // fired yet): nothing more is counted or started.
    while (next < ids.length && !stop.signal.aborted && refusal === null && left() > 0) {
      const i = next++;
      const refused = await enforce(env.quota, req, "saved-places", { daily: { "places.getPlace": 1 } });
      if (refused) {
        refusal ??= refused;
        return;
      }
      counted++;
      // Counted, so started, even if the deadline came while the counter was
      // asked (the lookup is then cancelled at once: at most one per worker).
      const b = await lookupOne(ids[i], env.placesKey!, fetchFn, stop.signal);
      if (!stop.signal.aborted) out[i] = b;
    }
  };
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<void>((resolve) => {
    timer = setTimeout(() => {
      stop.abort();
      resolve();
    }, Math.max(0, left()));
  });
  await Promise.race([Promise.all(Array.from({ length: Math.min(CONCURRENCY, ids.length) }, worker)), deadline]);
  clearTimeout(timer);
  stop.abort(); // nothing more after the answer
  // Refused before anything was looked up: say so (429 or 503). Otherwise the
  // places that were looked up, and the rest as unavailable.
  if (refusal !== null && counted === 0) return refusal;
  // Hours carry the server's clock, so the app can judge "open" even when
  // the phone's clock is wrong.
  return json(200, key === "hours" ? { hours: out, serverTime: new Date().toISOString() } : { places: out });
}
