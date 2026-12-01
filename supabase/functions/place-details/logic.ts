// place-details: what the smart card shows about one place (TASK-UI-4).
// Called only when the guest opens a card, never during search, so search
// keeps its budget and the pricier Places fields are paid for only on open.
//
// Every value returned comes from Google Places and is checked here: links
// must be https on the expected hosts, text is trimmed and capped, booleans
// are passed only when Places reports them. Nothing is filled in.
//
// Same access rule as places-search: callers send a publishable key, checked
// in code because verify_jwt is off for these functions.

import { httpsUrl, parsePublishableKeys, photoAuthors, type PhotoAuthor } from "../places-search/logic.ts";
import { PHOTO_NAME } from "../place-photo/logic.ts";
import { enforce, type Quota } from "../_shared/quota.ts";
import { DEFAULT_GEMINI_MODEL, type GeminiConfig } from "../places-search/gemini.ts";
import { ATTRIBUTES, explain, type Fact, MIN_TAKE_MS, orderReviews, parseTakeInput, type Take } from "./take.ts";

export { ATTRIBUTES };

export const PLACE_ID = /^[A-Za-z0-9_-]{1,300}$/;
export const MAX_PHOTOS = 5;
export const MAX_REVIEWS = 5;
export const MAX_TEXT = 1500;
/** Reviews are shown whole; one longer than this is left out, never cut. */
export const MAX_REVIEW_TEXT = 20_000;
const UPSTREAM_TIMEOUT_MS = 8000;


export const FIELD_MASK = [
  "id",
  "photos",
  "reviews",
  "editorialSummary",
  "reviewSummary",
  "websiteUri",
  "googleMapsUri",
  "rating",
  "priceLevel",
  "primaryTypeDisplayName",
  ...ATTRIBUTES,
].join(",");

export type Env = {
  placesKey: string | undefined;
  publishableKeys: string | undefined;
  geminiKey?: string | undefined;
  geminiModel?: string | undefined;
  /** Rate limits (_shared/quota.ts). Without one, nothing upstream is called. */
  quota?: Quota;
};

/** Whole request budget, under the app's 15 s timeout: Places, then Gemini with what is left. */
export const REQUEST_BUDGET_MS = 11_000;

type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

export type DetailPhoto = { name: string; authors: PhotoAuthor[]; mapsUri: string | null };
export type DetailReview = {
  authorName: string;
  authorUri: string | null;
  authorPhotoUri: string | null;
  rating: number | null;
  relativeTime: string | null;
  text: string;
  mapsUri: string | null;
};
export type Details = {
  placeId: string;
  photos: DetailPhoto[];
  reviews: DetailReview[];
  editorialSummary: string | null;
  reviewSummary: { text: string; disclosure: string | null } | null;
  websiteUri: string | null;
  mapsUri: string | null;
  attributes: Partial<Record<(typeof ATTRIBUTES)[number], boolean>>;
  rating: number | null;
  priceLevel: number | null;
  /** Google's name for the kind of place (for example "Ramen Restaurant"). */
  typeName: string | null;
};

export type DetailsAnswer = Details & { take: Take; why: Fact[] };

const PRICE_LEVELS: Record<string, number> = {
  PRICE_LEVEL_INEXPENSIVE: 1,
  PRICE_LEVEL_MODERATE: 2,
  PRICE_LEVEL_EXPENSIVE: 3,
  PRICE_LEVEL_VERY_EXPENSIVE: 4,
};

const GOOGLE_HOSTS = ["google.com", "maps.app.goo.gl"];

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/** Trimmed text, capped at [max] characters; null when empty or not a string. */
export function cleanText(value: unknown, max = MAX_TEXT): string | null {
  if (typeof value !== "string") return null;
  const t = value.trim();
  if (!t) return null;
  return t.length > max ? `${t.slice(0, max - 1).trimEnd()}…` : t;
}

/** Places sends localized text as { text, languageCode }. */
function localized(value: unknown): string | null {
  return cleanText((value as { text?: unknown })?.text);
}

/** Localized text kept whole: null when empty or longer than [MAX_REVIEW_TEXT] (never cut). */
function wholeText(value: unknown): string | null {
  const t = (value as { text?: unknown })?.text;
  if (typeof t !== "string") return null;
  const s = t.trim();
  return s && s.length <= MAX_REVIEW_TEXT ? s : null;
}

/** A website link: http or https only (many restaurant sites are still http). */
export function webUrl(value: unknown): string | null {
  if (typeof value !== "string") return null;
  try {
    const u = new URL(value);
    return u.protocol === "https:" || u.protocol === "http:" ? u.toString() : null;
  } catch {
    return null;
  }
}

/** Google's `photos`, at most [max], each with a valid name and its authors. */
export function mapPhotos(raw: unknown, max: number): DetailPhoto[] {
  const photos: DetailPhoto[] = [];
  for (const p of Array.isArray(raw) ? raw : []) {
    if (photos.length >= max) break;
    const name = (p as { name?: unknown })?.name;
    if (typeof name !== "string" || !PHOTO_NAME.test(name)) continue;
    // Google requires crediting the photo's authors; a photo without one isn't shown.
    const authors = photoAuthors(p);
    if (authors.length === 0) continue;
    photos.push({ name, authors, mapsUri: httpsUrl((p as { googleMapsUri?: unknown }).googleMapsUri, GOOGLE_HOSTS) });
  }
  return photos;
}

export function mapDetails(data: unknown, placeId: string): Details {
  const d = (data ?? {}) as Record<string, unknown>;

  const photos = mapPhotos(d.photos, MAX_PHOTOS);

  const reviews: DetailReview[] = [];
  for (const r of Array.isArray(d.reviews) ? d.reviews : []) {
    if (reviews.length >= MAX_REVIEWS) break;
    const rv = r as Record<string, unknown>;
    const author = rv.authorAttribution as { displayName?: unknown; uri?: unknown; photoUri?: unknown } | undefined;
    const authorName = cleanText(author?.displayName, 100);
    const text = wholeText(rv.text) ?? wholeText(rv.originalText);
    if (!authorName || !text) continue;
    const rating = typeof rv.rating === "number" && rv.rating >= 1 && rv.rating <= 5 ? rv.rating : null;
    reviews.push({
      authorName,
      authorUri: httpsUrl(author?.uri),
      authorPhotoUri: httpsUrl(author?.photoUri, ["googleusercontent.com"]),
      rating,
      relativeTime: cleanText(rv.relativePublishTimeDescription, 60),
      text,
      mapsUri: httpsUrl(rv.googleMapsUri, GOOGLE_HOSTS),
    });
  }

  const summary = d.reviewSummary as { text?: unknown; disclosureText?: unknown } | undefined;
  const summaryText = localized(summary?.text);

  const attributes: Details["attributes"] = {};
  for (const a of ATTRIBUTES) {
    if (typeof d[a] === "boolean") attributes[a] = d[a] as boolean;
  }

  return {
    placeId,
    photos,
    reviews,
    editorialSummary: localized(d.editorialSummary),
    reviewSummary: summaryText ? { text: summaryText, disclosure: localized(summary?.disclosureText) } : null,
    websiteUri: webUrl(d.websiteUri),
    mapsUri: httpsUrl(d.googleMapsUri, GOOGLE_HOSTS),
    attributes,
    rating: typeof d.rating === "number" && d.rating >= 1 && d.rating <= 5 ? d.rating : null,
    priceLevel: typeof d.priceLevel === "string" ? PRICE_LEVELS[d.priceLevel] ?? null : null,
    typeName: cleanText((d.primaryTypeDisplayName as { text?: unknown })?.text, 40),
  };
}

export async function handle(req: Request, env: Env, fetchFn: FetchFn, now: () => number = Date.now): Promise<Response> {
  const started = now();
  if (req.method !== "POST") return json(405, { error: "Use POST." });

  const allowed = parsePublishableKeys(env.publishableKeys);
  const apikey = req.headers.get("apikey");
  if (!apikey || !allowed.includes(apikey)) return json(401, { error: "Unauthorized." });

  if (!env.placesKey) {
    console.error("place-details: GOOGLE_MAPS_API_KEY is not set");
    return json(500, { error: "Details are not configured." });
  }

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json(400, { error: "Body must be valid JSON." });
  }
  const placeId = (body as { placeId?: unknown })?.placeId;
  if (typeof placeId !== "string" || !PLACE_ID.test(placeId)) {
    return json(400, { error: "placeId must be a Places place ID." });
  }

  // Rate limits (_shared/quota.ts), before the Places call: the caller's own
  // limit and the day's Place Details ceiling.
  const refused = await enforce(env.quota, req, "place-details", { daily: { "places.getPlace": 1 } });
  if (refused) return refused;

  let upstream: Response;
  try {
    upstream = await fetchFn(`https://places.googleapis.com/v1/places/${placeId}`, {
      method: "GET",
      headers: { "X-Goog-Api-Key": env.placesKey, "X-Goog-FieldMask": FIELD_MASK },
      signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
      redirect: "error",
    });
  } catch (e) {
    console.error("place-details: upstream request failed", (e as Error)?.name);
    return json(502, { error: "Details unavailable." });
  }
  if (upstream.status === 404) return json(404, { error: "Place not found." });
  if (!upstream.ok) {
    // Status only: never the place ID or Google's body.
    console.error("place-details: upstream status", upstream.status);
    return json(502, { error: "Details unavailable." });
  }

  let data: unknown;
  try {
    data = await upstream.json();
  } catch {
    return json(502, { error: "Details unavailable." });
  }
  const details = mapDetails(data, placeId);
  // Cravera's take and "Why this pick" (ADR 0005): checked in take.ts; any
  // Gemini failure falls back to the template take and no extra facts.
  const timeLeft = REQUEST_BUDGET_MS - (now() - started);
  // The day's Gemini ceiling, just before Gemini would be called. Refused (or
  // the counter can't be checked): no Gemini call, and the template take.
  const useGemini = Boolean(env.geminiKey) && timeLeft >= MIN_TAKE_MS &&
    (await enforce(env.quota, req, "place-details", { clientCost: 0, daily: { gemini: 1 } })) === null;
  const gemini: GeminiConfig | null = useGemini
    ? { key: env.geminiKey!, model: env.geminiModel || DEFAULT_GEMINI_MODEL, fetchFn }
    : null;
  // Counted, so made: with at least the time explain() needs to ask at all,
  // even if the counter took the rest of the budget.
  const { take, why, reviewOrder } = await explain(gemini, details, parseTakeInput(body), Math.max(REQUEST_BUDGET_MS - (now() - started), MIN_TAKE_MS));
  const answer: DetailsAnswer = { ...details, reviews: orderReviews(details.reviews, reviewOrder), take, why };
  return json(200, answer);
}
