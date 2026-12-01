// places-search: turns a craving + location into open-now restaurants from
// Google Places Text Search (New). Pure logic lives here so it can be tested
// without Deno or the network; index.ts only wires in env vars and fetch.
//
// Rules (AGENTS.md): every restaurant field comes from Google Places, the
// search is always open-now, and the Places key never leaves the server.
// Gemini (gemini.ts) only shapes the search text, and judges which places fit
// (it can hide or reorder places we found, never add one); open-now, the
// radius, the restaurant check and names to leave out are set here, in code.

import { enforce, isDailyRefusal, type Quota } from "../_shared/quota.ts";
import {
  type Candidate,
  DEFAULT_GEMINI_MODEL,
  fallbackIntent,
  type GeminiConfig,
  type Intent,
  judge,
  MAX_REVIEW_SNIPPET,
  MAX_REVIEWS,
  MAX_SUMMARY,
  NEED_FIELDS,
  needAnswer,
  type NeedField,
  nameKey,
  understand,
  UNDERSTAND_TIMEOUT_MS,
  validateIntent,
} from "./gemini.ts";

export const PLACES_URL = "https://places.googleapis.com/v1/places:searchText";

// Only the fields the card and the judge step need. Fewer fields = cheaper, and
// nothing extra leaks. The summaries and reviews (TASK-006; Enterprise +
// Atmosphere SKU) only go to Gemini, never into the answer or the logs.
export const FIELD_MASK = [
  "places.editorialSummary",
  "places.reviewSummary",
  "places.reviews",
  "places.id",
  "places.displayName",
  "places.formattedAddress",
  "places.location",
  "places.priceLevel",
  "places.rating",
  "places.primaryTypeDisplayName",
  "places.types",
  "places.photos",
  "places.currentOpeningHours.openNow",
  // Card hours (TASK-UI-5): the same Enterprise tier as openNow, rating and price.
  "places.currentOpeningHours.nextCloseTime",
  "places.currentOpeningHours.weekdayDescriptions",
  "places.currentOpeningHours.periods",
  "places.utcOffsetMinutes",
  "places.timeZone",
  // What a guest can need (TASK-012). The same price tier as the reviews and
  // summaries above ("Text Search Enterprise + Atmosphere", checked against
  // Google's field list on 2026-11-30), so the request costs what it did.
  ...NEED_FIELDS.map((f) => `places.${f}`),
].join(",");

export const DEFAULT_RADIUS_M = 5000;
export const MIN_RADIUS_M = 500;
export const MAX_RADIUS_M = 20000;
export const MAX_QUERY_LENGTH = 200;
export const MAX_ABS_LATITUDE = 85;
/** At most this many place IDs to leave out (places already shown; TASK-005). */
export const MAX_EXCLUDED = 100;
/** Places IDs are short URL-safe strings; anything else is dropped. */
const PLACE_ID = /^[A-Za-z0-9_-]{1,300}$/;
const UPSTREAM_TIMEOUT_MS = 8000;
/**
 * The whole request must answer within this, below the app's 15 s timeout:
 * a step that wouldn't fit is skipped (curation, the relaxed retry), so a
 * slow Gemini never costs the guest a result Places already gave.
 */
export const REQUEST_BUDGET_MS = 11_000;
const MIN_CURATE_MS = 1500;
/** Fewer open places than this, and the intent has another search text: one more search (TASK-006). */
export const THIN_RESULTS = 5;
/** Time the extra search must leave for judging. */
const MIN_ALT_SEARCH_MS = 1500 + MIN_CURATE_MS;
/**
 * The "understand" step on its own (TASK-UI-4): shown while the search runs,
 * so it answers fast or falls back to the guest's own words.
 */
export const UNDERSTAND_BUDGET_MS = 4000;
/** Time kept for the relaxed Places retry after a priced search finds nothing. */
const MIN_RETRY_MS = 2000;
/** "Close by" when the place is within this. */
const NEAR_M = 1500;
const HIGHLY_RATED = 4.5;
const EARTH_RADIUS_M = 6_371_000;

export type SearchInput = {
  query: string;
  latitude: number;
  longitude: number;
  radiusMeters: number;
  /**
   * Places already shown in this search session, from the app; left out of
   * the answer. Untrusted: only well-formed IDs, at most [MAX_EXCLUDED].
   */
  excludePlaceIds: string[];
  /** The intent of the search being refined, from the app. Untrusted: validated. */
  previousIntent: Intent | null;
  /** The guest's local hour (0-23), so "late-night" or "breakfast" make sense. */
  localHour: number | null;
  /**
   * "understand": only read the craving and return the intent (no Places
   * call), so the app can show it while it searches. "search" (default):
   * the whole search.
   */
  mode: "understand" | "search";
  /**
   * How long the app will still wait for this answer, in milliseconds (its
   * own deadline after the understand step). Untrusted, so it can only
   * shorten [REQUEST_BUDGET_MS], never lengthen it.
   */
  budgetMs: number | null;
  /**
   * The app can show "these are the closest matches" (TASK-006). Without it
   * (an older app), places the judge rejected are never sent: that app would
   * show them as matches.
   */
  closestOk: boolean;
  /**
   * The intent this search was understood as, from a previous "understand"
   * answer the app passes back, so it isn't asked for twice. Untrusted:
   * validated like [previousIntent]; it only steers the Places text, type and
   * price, which the caller already controls through [query].
   */
  understoodIntent: Intent | null;
  /**
   * Whether Gemini read [understoodIntent] (false: it is the fallback of the
   * guest's own words). Untrusted, but it can only save work: false skips
   * Gemini (no second reading, no curation), as the one-call search does.
   */
  intentUnderstood: boolean;
  /**
   * Cheaper / Closer from the app (TASK-006): the price level and distance of
   * the place on screen. Only places strictly cheaper (with a known price) or
   * strictly nearer are returned; none is "nothing cheaper / closer", never a
   * place that isn't. Untrusted, but it can only narrow the answer and never
   * adds a Places call (Cheaper skips the relaxed retry).
   */
  than: { priceLevel: number | null; distanceMeters: number | null };
};

export type RestaurantResult = {
  placeId: string;
  name: string;
  address: string | null;
  cuisine: string | null;
  priceLevel: number | null;
  rating: number | null;
  distanceMeters: number;
  photoName: string | null;
  /** Google requires showing the photo author's name (and link) with the photo. */
  photoAuthor: string | null;
  photoAuthorUri: string | null;
  /** Every author of the photo, with link and avatar when Google gives them (TASK-UI-2). */
  photoAuthors: PhotoAuthor[];
  /** The photo on Google Maps; Google requires a link to it. */
  photoMapsUri: string | null;
  latitude: number;
  longitude: number;
  /**
   * Why this pick, built in code from this result's Places facts and the
   * intent (price, distance, rating). Never text from the model.
   */
  reasons: string[];
  /** Google's next closing time (ISO, UTC), when it is ahead and within a week. */
  closesAt: string | null;
  /** The place's UTC offset in minutes, so the app shows its local time. */
  utcOffsetMinutes: number | null;
  /** Google's hours for today at the place, without the weekday ("11:00 AM – 10:00 PM"). */
  hoursToday: string | null;
  /** The place's own date that [hoursToday] is for ("2026-11-29"). */
  hoursDate: string | null;
  /** When that date ends at the place (ISO, UTC), from its time zone when known. */
  dayEndsAt: string | null;
  /**
   * [closesAt] on the place's own clock ("2026-11-30T02:00"), from its time
   * zone, so a daylight-saving change can't shift it. Null without a zone.
   */
  closesLocal: string | null;
  /** Places types, for curation only; removed before the answer is sent. */
  types?: string[];
  /**
   * Google's summary and review snippets, for the judge step only (TASK-006);
   * removed before the answer is sent and never logged.
   */
  evidence?: { summary: string | null; reviews: string[] };
  /** Gemini's fit when the judge step ran and kept this place (TASK-006); a label only. */
  fit?: "strong" | "partial";
  /**
   * Google's own yes or no for each thing a guest can need (TASK-012); a
   * field Google didn't send is absent. For the check only; removed before
   * the answer is sent.
   */
  attributes?: Partial<Record<NeedField, boolean>>;
  /**
   * What the guest needed and what Google says about it for this place
   * (TASK-012), in the server's words. Only when the intent has needs.
   */
  checked?: CheckedNeed[];
};

/** One need, checked against Google's field: its answer, and our wording of it. */
export type CheckedNeed = { need: NeedField; state: "yes" | "no" | "unknown"; text: string };

/**
 * Each need of the intent against this place's own Google fields (TASK-012):
 * true is "yes", false is "no", a field Google didn't send is "unknown".
 * Nothing here comes from Gemini but which needs to look at, and those are
 * names from a fixed list.
 */
export function checkNeeds(r: RestaurantResult, needs: NeedField[]): CheckedNeed[] {
  return needs.map((need) => ({ need, ...needAnswer(need, r.attributes?.[need]) }));
}

/** How many of the needs Google confirms for this place. */
function confirmed(r: RestaurantResult, needs: NeedField[]): number {
  return needs.filter((n) => r.attributes?.[n] === true).length;
}

/** Whether Google says no to any of the needs for this place. */
function denied(r: RestaurantResult, needs: NeedField[]): boolean {
  return needs.some((n) => r.attributes?.[n] === false);
}

export type Env = {
  placesKey: string | undefined;
  publishableKeys: string | undefined;
  /** Optional: without it, search uses the raw text and Places order. */
  geminiKey?: string | undefined;
  geminiModel?: string | undefined;
  /** Milliseconds clock; tests replace it. */
  now?: () => number;
  /** Rate limits (_shared/quota.ts). Without one, nothing upstream is called. */
  quota?: Quota;
};

type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

/** Returns the input if valid, or an error message for a 400. */
export function parseInput(body: unknown): SearchInput | string {
  if (typeof body !== "object" || body === null) return "Body must be a JSON object.";
  const b = body as Record<string, unknown>;
  const query = typeof b.query === "string" ? b.query.trim() : "";
  if (query.length === 0) return "query is required.";
  if (query.length > MAX_QUERY_LENGTH) return `query must be at most ${MAX_QUERY_LENGTH} characters.`;
  const { latitude, longitude } = b;
  // Near a pole the search box would be wider than Google allows (180°), and
  // there are no restaurants there, so those searches are refused.
  if (typeof latitude !== "number" || !Number.isFinite(latitude) || Math.abs(latitude) > MAX_ABS_LATITUDE) {
    return `latitude must be a number between -${MAX_ABS_LATITUDE} and ${MAX_ABS_LATITUDE}.`;
  }
  if (typeof longitude !== "number" || !Number.isFinite(longitude) || longitude < -180 || longitude > 180) {
    return "longitude must be a number between -180 and 180.";
  }
  let radiusMeters = DEFAULT_RADIUS_M;
  if (b.radiusMeters !== undefined) {
    if (typeof b.radiusMeters !== "number" || !Number.isFinite(b.radiusMeters)) {
      return "radiusMeters must be a number.";
    }
    radiusMeters = Math.min(MAX_RADIUS_M, Math.max(MIN_RADIUS_M, b.radiusMeters));
  }
  // Both are optional hints: a bad value is ignored, not an error.
  const previousIntent = b.previousIntent === undefined ? null : validateIntent(b.previousIntent);
  const localHour = Number.isInteger(b.localHour) && (b.localHour as number) >= 0 && (b.localHour as number) <= 23
    ? b.localHour as number
    : null;
  // A hint too: malformed entries are dropped, the list is capped.
  const excludePlaceIds = Array.isArray(b.excludePlaceIds)
    ? [...new Set(b.excludePlaceIds.filter((id): id is string => typeof id === "string" && PLACE_ID.test(id)))].slice(-MAX_EXCLUDED)
    : [];
  const mode = b.mode === "understand" ? "understand" : "search";
  const budgetMs = typeof b.budgetMs === "number" && Number.isFinite(b.budgetMs) && b.budgetMs > 0 ? b.budgetMs : null;
  const understoodIntent = b.intent === undefined ? null : validateIntent(b.intent);
  const intentUnderstood = b.intentUnderstood === true;
  const closestOk = b.closestOk === true;
  // Hints too: a bad value is ignored.
  const t = typeof b.than === "object" && b.than !== null ? b.than as Record<string, unknown> : {};
  const than = {
    priceLevel: Number.isInteger(t.priceLevel) && (t.priceLevel as number) >= 0 && (t.priceLevel as number) <= 4 ? t.priceLevel as number : null,
    // 0 is valid: distances are rounded to whole meters, and nothing is nearer than 0.
    distanceMeters: typeof t.distanceMeters === "number" && Number.isFinite(t.distanceMeters) && t.distanceMeters >= 0 ? t.distanceMeters : null,
  };
  return { query, latitude, longitude, radiusMeters, previousIntent, localHour, excludePlaceIds, mode, understoodIntent, intentUnderstood, budgetMs, closestOk, than };
}

function wrapLongitude(lng: number): number {
  return ((((lng + 180) % 360) + 360) % 360) - 180;
}

/**
 * Text Search (New) only *restricts* to a rectangle, so we send the box around
 * the circle and then drop anything outside the circle in [mapPlaces].
 */
/** Places price names for the intent's levels 1-4. */
const PRICE_NAMES = ["", "PRICE_LEVEL_INEXPENSIVE", "PRICE_LEVEL_MODERATE", "PRICE_LEVEL_EXPENSIVE", "PRICE_LEVEL_VERY_EXPENSIVE"];

/**
 * The intent's search text goes to Places, and with [withPrice] its price
 * levels too ("cheaper" must change what Google returns; TASK-005). Type and
 * distance only steer curation. The caller retries without the price filter
 * if it leaves nothing, so a filter never turns a match into "nothing open".
 */
export function buildRequestBody(input: SearchInput, intent: Intent = fallbackIntent(input.query), withPrice = false) {
  // Same sphere as distanceMeters, plus 1% margin, so the box always holds the
  // whole circle; mapPlaces then drops the corners.
  const angular = (input.radiusMeters * 1.01) / EARTH_RADIUS_M;
  const toDeg = (r: number) => (r * 180) / Math.PI;
  const dLat = toDeg(angular);
  const cosLat = Math.cos((input.latitude * Math.PI) / 180);
  const dLng = Math.sin(angular) >= cosLat ? 179 : Math.min(toDeg(Math.asin(Math.sin(angular) / cosLat)), 179);
  return {
    textQuery: intent.textQuery,
    ...(withPrice && intent.priceLevels.length > 0 ? { priceLevels: intent.priceLevels.map((l) => PRICE_NAMES[l]) } : {}),
    includedType: "restaurant",
    // Without this, Google may skip the type filter (e.g. for an address query).
    strictTypeFiltering: true,
    openNow: true,
    pageSize: 20,
    locationRestriction: {
      rectangle: {
        low: {
          latitude: Math.max(-90, input.latitude - dLat),
          longitude: wrapLongitude(input.longitude - dLng),
        },
        high: {
          latitude: Math.min(90, input.latitude + dLat),
          longitude: wrapLongitude(input.longitude + dLng),
        },
      },
    },
  };
}

/** Great-circle distance in meters. */
export function distanceMeters(lat1: number, lng1: number, lat2: number, lng2: number): number {
  const r = EARTH_RADIUS_M;
  const toRad = (d: number) => (d * Math.PI) / 180;
  const dLat = toRad(lat2 - lat1);
  const dLng = toRad(lng2 - lng1);
  const a = Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLng / 2) ** 2;
  return 2 * r * Math.asin(Math.sqrt(a));
}

const PRICE_LEVELS: Record<string, number> = {
  PRICE_LEVEL_FREE: 0,
  PRICE_LEVEL_INEXPENSIVE: 1,
  PRICE_LEVEL_MODERATE: 2,
  PRICE_LEVEL_EXPENSIVE: 3,
  PRICE_LEVEL_VERY_EXPENSIVE: 4,
};

/** Restaurant types in Places are "restaurant" or "<kind>_restaurant". */
export function isRestaurant(types: unknown): boolean {
  return Array.isArray(types) &&
    types.some((t) => t === "restaurant" || (typeof t === "string" && t.endsWith("_restaurant")));
}

/**
 * Maps the Places response to card data. Deny by default: a place is kept
 * only if Places says it is open now, it is a restaurant, and it is inside
 * the search circle.
 * A missing optional field becomes null, never a made-up value.
 */
export function mapPlaces(data: unknown, input: SearchInput, now = Date.now(), counts?: { justClosed: number }): RestaurantResult[] {
  const places = (data as { places?: unknown })?.places;
  if (!Array.isArray(places)) return [];
  const results: RestaurantResult[] = [];
  for (const p of places) {
    const id = typeof p?.id === "string" ? p.id : null;
    const name = typeof p?.displayName?.text === "string" ? p.displayName.text : null;
    const lat = p?.location?.latitude;
    const lng = p?.location?.longitude;
    if (!id || !name || typeof lat !== "number" || typeof lng !== "number") continue;
    if (p?.currentOpeningHours?.openNow !== true) continue;
    // Google said open, but its own closing time has already passed: closed.
    const closing = typeof p.currentOpeningHours.nextCloseTime === "string" ? Date.parse(p.currentOpeningHours.nextCloseTime) : NaN;
    if (Number.isFinite(closing) && closing <= now) {
      // Counted (not shown): "few open places" must not change because one
      // closed in flight, or it could cost an extra Places call.
      if (counts) counts.justClosed++;
      continue;
    }
    if (!isRestaurant(p?.types)) continue;
    const distance = distanceMeters(input.latitude, input.longitude, lat, lng);
    if (distance > input.radiusMeters) continue;
    results.push({
      placeId: id,
      name,
      address: typeof p.formattedAddress === "string" ? p.formattedAddress : null,
      cuisine: typeof p.primaryTypeDisplayName?.text === "string" ? p.primaryTypeDisplayName.text : null,
      priceLevel: PRICE_LEVELS[p.priceLevel] ?? null,
      rating: typeof p.rating === "number" ? p.rating : null,
      distanceMeters: Math.round(distance),
      photoName: typeof p.photos?.[0]?.name === "string" ? p.photos[0].name : null,
      ...photoAuthor(p.photos?.[0]),
      photoAuthors: photoAuthors(p.photos?.[0]),
      photoMapsUri: photoMapsUri(p.photos?.[0]),
      latitude: lat,
      longitude: lng,
      reasons: [],
      ...hoursOf(p, now),
      // For curation only (e.g. "seafood_restaurant"); not sent to the app.
      types: (p.types as unknown[]).filter((t): t is string => typeof t === "string").slice(0, 12),
      evidence: evidenceOf(p),
      // Google's own booleans only; anything else is "Google doesn't say".
      attributes: Object.fromEntries(NEED_FIELDS.filter((f) => typeof p[f] === "boolean").map((f) => [f, p[f] as boolean])),
    });
  }
  return results;
}

const WEEK_MS = 7 * 24 * 60 * 60 * 1000;
/** Google's English weekday labels, by `getUTCDay()` (Sunday = 0). */
const WEEKDAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

/**
 * Today's hours from Google's own fields only (TASK-UI-5): the next closing
 * time if it is ahead and within a week, the place's UTC offset, and today's
 * line of Google's weekly hours (Monday first), picked by the place's own day.
 */
export function hoursOf(
  p: Record<string, any>,
  now: number,
): Pick<RestaurantResult, "closesAt" | "utcOffsetMinutes" | "hoursToday" | "hoursDate" | "dayEndsAt" | "closesLocal"> {
  const hours = p?.currentOpeningHours;
  const close = typeof hours?.nextCloseTime === "string" ? Date.parse(hours.nextCloseTime) : NaN;
  const closesAt = Number.isFinite(close) && close > now && close - now <= WEEK_MS ? new Date(close).toISOString() : null;
  const offset = p?.utcOffsetMinutes;
  const utcOffsetMinutes = Number.isInteger(offset) && Math.abs(offset) <= 14 * 60 ? offset as number : null;
  const zone = typeof p?.timeZone?.id === "string" ? p.timeZone.id : null;
  // The place's own clock: its time zone when Google gives one (right across
  // daylight-saving changes), else its current offset (for the date only).
  const wall = (t: number) => zone ? zoneWall(t, zone) : utcOffsetMinutes !== null ? offsetWall(t, utcOffsetMinutes) : null;
  const today = wall(now);
  const closesLocal = closesAt && zone ? zoneWall(close, zone) : null;
  let hoursToday: string | null = null;
  let hoursDate: string | null = null;
  const week = hours?.weekdayDescriptions;
  if (today && Array.isArray(week)) {
    const [y, m, d] = today.slice(0, 10).split("-").map(Number);
    const name = WEEKDAYS[new Date(Date.UTC(y, m - 1, d)).getUTCDay()];
    // Found by its label, not its position: Google's order depends on the
    // language. Exactly one line for the day, or none is shown.
    const lines = week.filter((l): l is string => typeof l === "string" && l.startsWith(`${name}:`));
    const text = lines.length === 1 ? lines[0].slice(name.length + 1).replace(/\s+/g, " ").trim() : "";
    // Shown only when the place is open now in a shift that began today: in
    // last night's shift (just after midnight), today's line alone would
    // leave out the hours it is open right now.
    if (text.length > 0 && text.length <= 60 && shiftStartedToday(hours?.periods, today)) hoursToday = text;
  }
  if (today) hoursDate = today.slice(0, 10);
  // The first moment the place's wall clock shows a later date: found by
  // halving (to the minute), so any daylight-saving rule of the zone holds.
  let dayEndsAt: string | null = null;
  if (today) {
    const date = today.slice(0, 10);
    let lo = now, hi = now + 26 * 3_600_000;
    if ((wall(hi) ?? "") > date) {
      while (hi - lo > 60_000) {
        const mid = Math.floor((lo + hi) / 2);
        if ((wall(mid) ?? "").slice(0, 10) > date) hi = mid; else lo = mid;
      }
      // Midnight is on a whole minute, and it lies in (lo, hi], less than a minute wide.
      dayEndsAt = new Date(Math.floor(lo / 60_000) * 60_000 + 60_000).toISOString();
    }
  }
  return { closesAt, utcOffsetMinutes, hoursToday, hoursDate, dayEndsAt, closesLocal };
}

/**
 * Whether the opening period the place is in at [nowWall] (its own wall
 * time, "2026-06-02T00:30") began on that same date. Google's current
 * periods carry dates. A period with no close (open around the clock)
 * counts as today's. Anything unknown (a truncated opening included) is
 * false, so the line is hidden.
 */
export function shiftStartedToday(periods: unknown, nowWall: string): boolean {
  if (!Array.isArray(periods)) return false;
  const wallOf = (point: any): string | null => {
    const d = point?.date;
    if (!Number.isInteger(d?.year) || !Number.isInteger(d?.month) || !Number.isInteger(d?.day)) return null;
    if (!Number.isInteger(point?.hour) || !Number.isInteger(point?.minute)) return null;
    const two = (n: number) => String(n).padStart(2, "0");
    return `${d.year}-${two(d.month)}-${two(d.day)}T${two(point.hour)}:${two(point.minute)}`;
  };
  for (const p of periods) {
    if (p?.open && !p?.close && periods.length === 1) return true; // open 24/7
    const open = wallOf(p?.open);
    const close = wallOf(p?.close);
    if (open === null || close === null) continue;
    // A clipped opening (Google cuts periods at the start of its week and
    // marks them truncated) hides when the shift really began: unknown.
    if (open <= nowWall && nowWall < close) return p.open.truncated !== true && open.slice(0, 10) === nowWall.slice(0, 10);
  }
  return false;
}

/** [t] on the wall clock of IANA zone [zone] ("2026-11-30T02:00"), or null for an unknown zone. */
export function zoneWall(t: number, zone: string): string | null {
  try {
    const parts = Object.fromEntries(
      new Intl.DateTimeFormat("en-US", {
        timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23",
      }).formatToParts(new Date(t)).map((x) => [x.type, x.value]),
    );
    return `${parts.year}-${parts.month}-${parts.day}T${parts.hour}:${parts.minute}`;
  } catch {
    return null;
  }
}

function offsetWall(t: number, offsetMinutes: number): string {
  return new Date(t + offsetMinutes * 60_000).toISOString().slice(0, 16);
}

/** Google text of a localized-text field ({ text }), whitespace collapsed, cut to [max]. */
function snippet(value: unknown, max: number): string | null {
  const t = (value as { text?: unknown })?.text;
  if (typeof t !== "string") return null;
  const s = t.replace(/\s+/g, " ").trim();
  return s ? s.slice(0, max) : null;
}

/** What Google says about a place, for the judge step only. */
export function evidenceOf(p: Record<string, unknown>): { summary: string | null; reviews: string[] } {
  // editorialSummary is { text }; reviewSummary nests it: { text: { text } }.
  const summary = snippet(p.editorialSummary, MAX_SUMMARY) ??
    snippet((p.reviewSummary as { text?: unknown })?.text, MAX_SUMMARY);
  const reviews = Array.isArray(p.reviews)
    ? p.reviews
      .map((r) => snippet((r as { text?: unknown })?.text, MAX_REVIEW_SNIPPET) ?? snippet((r as { originalText?: unknown })?.originalText, MAX_REVIEW_SNIPPET))
      .filter((r): r is string => r !== null)
      .slice(0, MAX_REVIEWS)
    : [];
  return { summary, reviews };
}

export type PhotoAuthor = { name: string; uri: string | null; avatarUri: string | null };

/** An https URL (Google sends some as "//host/..."), optionally only on [hosts] or their subdomains. */
export function httpsUrl(value: unknown, hosts?: string[]): string | null {
  if (typeof value !== "string") return null;
  try {
    const parsed = new URL(value.startsWith("//") ? `https:${value}` : value);
    if (parsed.protocol !== "https:") return null;
    if (hosts && !hosts.some((h) => parsed.hostname === h || parsed.hostname.endsWith(`.${h}`))) return null;
    return parsed.toString();
  } catch {
    return null;
  }
}

/** Every author attribution of a photo that has a name (Google requires crediting all): links only if https, avatars only from Google's image host. */
export function photoAuthors(photo: unknown): PhotoAuthor[] {
  const list = (photo as { authorAttributions?: unknown })?.authorAttributions;
  if (!Array.isArray(list)) return [];
  const authors: PhotoAuthor[] = [];
  for (const a of list as { displayName?: unknown; uri?: unknown; photoUri?: unknown }[]) {
    const name = typeof a?.displayName === "string" ? a.displayName.trim() : "";
    if (!name) continue;
    authors.push({ name, uri: httpsUrl(a.uri), avatarUri: httpsUrl(a.photoUri, ["googleusercontent.com"]) });
  }
  return authors;
}

/** The first author of a photo (kept for app builds from before TASK-UI-2). */
export function photoAuthor(photo: unknown): { photoAuthor: string | null; photoAuthorUri: string | null } {
  const [first] = photoAuthors(photo);
  return { photoAuthor: first?.name ?? null, photoAuthorUri: first?.uri ?? null };
}

/** The photo's page on Google Maps, only if it is an https Google link. */
export function photoMapsUri(photo: unknown): string | null {
  return httpsUrl((photo as { googleMapsUri?: unknown })?.googleMapsUri, ["google.com", "maps.app.goo.gl"]);
}

/** SUPABASE_PUBLISHABLE_KEYS may be a JSON object/array of keys or a plain string. */
export function parsePublishableKeys(raw: string | undefined): string[] {
  if (!raw) return [];
  try {
    const parsed = JSON.parse(raw);
    const values = Array.isArray(parsed) ? parsed : typeof parsed === "object" && parsed ? Object.values(parsed) : [parsed];
    return values.filter((v): v is string => typeof v === "string" && v.length > 0);
  } catch {
    return raw.split(",").map((s) => s.trim()).filter((s) => s.length > 0);
  }
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/**
 * A call that has been counted against the rate limits is always made, with
 * at least this long, even if the request's time ran out while the counter
 * was being asked: a counted call that isn't made would use up the day's
 * ceiling for nothing.
 */
export const MIN_DISPATCH_MS = 100;

/**
 * How long the understand-only call may take: what is left of the request
 * and of the understand step's own budget, which started when the request
 * did, so time spent asking the rate-limit counter comes off it. (The app
 * stops waiting for this step after 5 s; an answer that arrives later is
 * thrown away and the craving is read a second time by the search.)
 */
export function understandTime(leftMs: number, elapsedMs: number): number {
  return Math.max(Math.min(leftMs, UNDERSTAND_BUDGET_MS - elapsedMs), MIN_DISPATCH_MS);
}

export async function handle(req: Request, env: Env, fetchFn: FetchFn): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "Use POST." });

  // The gateway's JWT check doesn't understand publishable keys, so the
  // function checks the key itself. Fails closed if none are configured.
  const allowed = parsePublishableKeys(env.publishableKeys);
  const apikey = req.headers.get("apikey");
  if (!apikey || !allowed.includes(apikey)) return json(401, { error: "Unauthorized." });

  if (!env.placesKey) {
    console.error("places-search: GOOGLE_MAPS_API_KEY is not set");
    return json(500, { error: "Search is not configured." });
  }

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json(400, { error: "Body must be valid JSON." });
  }
  const input = parseInput(body);
  if (typeof input === "string") return json(400, { error: input });

  const now = env.now ?? Date.now;
  // The app's remaining wait (minus a second for the network) can only shorten the budget.
  const budget = input.budgetMs === null ? REQUEST_BUDGET_MS : Math.min(REQUEST_BUDGET_MS, Math.max(0, input.budgetMs - 1000));
  const deadline = now() + budget;
  const left = () => deadline - now();
  let gemini: GeminiConfig | null = env.geminiKey
    ? { key: env.geminiKey, model: env.geminiModel || DEFAULT_GEMINI_MODEL, fetchFn }
    : null;

  // No time for any call (the app is about to stop waiting): nothing is
  // called, so nothing is counted.
  if (left() <= 0) return json(502, { error: "Search failed. Try again." });

  // Rate limits (_shared/quota.ts), each just before the call it pays for.
  // Here: the caller's own limit, and the Gemini call that reads the craving
  // (not made when the app already did, or without Gemini).
  const given = input.understoodIntent;
  const reads = Boolean(gemini) && (input.mode === "understand" || !given);
  const refused = await enforce(env.quota, req, "places-search", { daily: { gemini: reads ? 1 : 0 } });
  if (refused) {
    // The caller's own limit, or a counter that can't be checked: that answer.
    if (!(reads && await isDailyRefusal(refused))) return refused;
    // Only the day's Gemini ceiling is reached (the caller was counted): this
    // request goes on without Gemini, on the guest's own words, as when
    // Gemini fails. Search must not stop for the day while Places has room.
    gemini = null;
  }

  // "understand" mode: only the intent, shown while the app searches. No
  // Places call; falls back to the guest's words like the full search does.
  if (input.mode === "understand") {
    const quick = understandTime(left(), now() - (deadline - budget));
    const read = gemini ? await understand(gemini, input.query, input.previousIntent, input.localHour, quick, UNDERSTAND_TIMEOUT_MS) : null;
    const intent = read ??
      (input.previousIntent ? fallbackRefine(input.previousIntent, input) : fallbackIntent(input.query));
    console.log("places-search: understand-only", gemini ? (read ? "ok" : "fallback") : "off");
    // A refine that can't be read safely without Gemini (see fallbackRefine).
    if (intent === null) return json(502, { error: "Search failed. Try again." });
    // `mode` marks this as an understand-only answer (an older server would
    // have answered with a whole search instead).
    return json(200, { mode: "understand", intent, understood: read !== null });
  }

  // 1. Understand, unless the app already did (and sends that intent back).
  //    Without Gemini, or if it fails, use the raw text; when refining, the
  //    new words always fit and the previous text is shortened.
  //    A fallback intent from the app is used as is, without Gemini (as when
  //    the one-call search falls back).
  const understood = given
    ? (input.intentUnderstood ? given : null)
    : (gemini ? await understand(gemini, input.query, input.previousIntent, input.localHour, Math.max(left(), MIN_DISPATCH_MS)) : null);
  // A refine that falls back keeps the previous (validated) filters.
  const fallback = understood ?? given ??
    (input.previousIntent ? fallbackRefine(input.previousIntent, input) : fallbackIntent(input.query));
  if (fallback === null) return json(502, { error: "Search failed. Try again." });
  let intent: Intent = fallback;

  // Cheaper / Closer, relative to the place on screen (TASK-006). Nothing is
  // cheaper than free: say so without a Places call. From $, one search
  // without a price filter (Google's filter has no "free"), and the strict
  // check below keeps only free places. Otherwise Google is asked only for
  // the lower paid levels.
  const { priceLevel: belowPrice, distanceMeters: within } = input.than;
  const relativeTo = belowPrice !== null ? "cheaper" : within !== null ? "closer" : null;
  if (belowPrice !== null && belowPrice <= 0) return json(200, { results: [], intent, nothing: "cheaper", compared: true });
  if (belowPrice === null && within === 0) return json(200, { results: [], intent, nothing: "closer", compared: true });
  if (belowPrice !== null) intent = { ...intent, priceLevels: Array.from({ length: belowPrice - 1 }, (_, i) => i + 1) };
  // Closer searches only inside the shown place's distance, so Google's page
  // holds nearer places (same number of calls); the strict check stays.
  const area: SearchInput = within === null
    ? input
    // Not floored at MIN_RADIUS_M (that is for the app's radius): a card 100 m
    // away searches 100 m, so its page can't fill with places 100-500 m away.
    : { ...input, radiusMeters: Math.min(input.radiusMeters, within) };
  const relative = (r: RestaurantResult) =>
    (belowPrice === null || (r.priceLevel !== null && r.priceLevel < belowPrice)) &&
    (within === null || r.distanceMeters < within);

  // 2. Search: the intent's text, with its price levels when it has any.
  //    Places already shown in this session are left out. Only when Google
  //    itself found nothing at that price is there one retry without it;
  //    exclusions never cause a retry, so a caller can't turn one search
  //    into two billable calls by excluding what it was shown.
  const excluded = new Set(input.excludePlaceIds);
  const fresh = (list: RestaurantResult[]) => list.filter((r) => !excluded.has(r.placeId) && relative(r));
  // Whether a place the guest could be shown was left out as already seen
  // (one that doesn't beat the card for Cheaper/Closer doesn't count).
  const seenSome = () => found.some((r) => excluded.has(r.placeId) && relative(r));
  const priced = intent.priceLevels.length > 0;
  // Cheaper / Closer never relax the price: for Cheaper nothing Google then
  // returns could be cheaper, and Closer must not cost more calls than the
  // search it narrows.
  const mayRelax = priced && relativeTo === null;
  // A priced search leaves time for the relaxed retry it may need.
  // The same reserve with or without Cheaper/Closer, so they never make a
  // call the plain search wouldn't (the retry itself stays off for them).
  const firstTimeout = () => Math.min(UPSTREAM_TIMEOUT_MS, priced ? left() - MIN_RETRY_MS : left());
  // No time left for Places: it isn't called, so it isn't counted.
  if (firstTimeout() <= 0) return json(502, { error: "Search failed. Try again." });
  // The day's Text Search ceiling, now that Places is about to be called:
  // both calls this search may make (the relaxed-price retry or the extra
  // search), or the one a Cheaper / Closer search makes. The caller was
  // already counted above.
  const refusedSearch = await enforce(env.quota, req, "places-search", {
    clientCost: 0,
    daily: { "places.searchText": relativeTo === null ? 2 : 1 },
  });
  if (refusedSearch) return refusedSearch;
  let answer = await searchPlaces(area, intent, env.placesKey, fetchFn, Math.max(firstTimeout(), MIN_DISPATCH_MS), priced);
  if (answer === null) return json(502, { error: "Search failed. Try again." });
  let price = priced ? "filter" : "none";
  // Only Google's own empty answer counts, not places our filters dropped
  // (closed, outside the circle): the caller controls those too.
  if (mayRelax && answer.googleEmpty) {
    // No time left to try without the price: say "Try again", never "nothing open".
    if (left() < MIN_RETRY_MS) return json(502, { error: "Search failed. Try again." });
    answer = await searchPlaces(area, intent, env.placesKey, fetchFn, Math.min(UPSTREAM_TIMEOUT_MS, left()), false);
    // A failed retry can't say "nothing open": let the app offer Try again.
    if (answer === null) return json(502, { error: "Search failed. Try again." });
    price = "relaxed";
  }
  // Names the guest said not to show ("not Dave's"), dropped in code.
  const unwanted = intent.excludeNames ?? [];
  const wanted = (list: RestaurantResult[]) =>
    list.filter((r) => {
      const key = ` ${nameKey(r.name)} `;
      // Whole words: "dave's" leaves out "Dave's Hot Chicken", not "Davenport Grill".
      return !unwanted.some((n) => key.includes(` ${n} `));
    });
  let found = wanted(answer.results);

  // One more search (TASK-006), only when the first found few open places
  // and Gemini gave another way to search; never after the relaxed price
  // retry, so a search makes at most 2 Places calls. "Few" counts every
  // open place Google gave, before names or places to leave out (both come
  // from the caller), so excluding can never cause the extra call.
  let alt = "none";
  // Places only the extra search found: shown only once the judge has checked them.
  const altOnly = new Set<string>();
  let altGoogle = 0;
  let altClosed = 0;
  // Only for an understood intent: its results always go to the judge. A
  // fallback intent from the app (intentUnderstood false) skips the judge, so
  // its other way to search could add places unrelated to the craving.
  const altQuery = understood ? intent.altQueries?.[0] : undefined;
  // Not for Cheaper / Closer: their narrower search is thin by design, and it
  // must not cost more calls than the search it narrows.
  const wantsAlt = Boolean(altQuery) && price !== "relaxed" && relativeTo === null && answer.results.length + answer.justClosed < THIN_RESULTS;
  // Needed but no time left: counts as failed below (the search is incomplete).
  if (wantsAlt && left() < MIN_ALT_SEARCH_MS) alt = "no-time";
  if (wantsAlt && altQuery && alt === "none") {
    const more = await searchPlaces(
      area,
      { ...intent, textQuery: altQuery },
      env.placesKey,
      fetchFn,
      Math.min(UPSTREAM_TIMEOUT_MS, left() - MIN_CURATE_MS),
      price === "filter",
    );
    alt = more ? "ok" : "failed";
    // A failed extra search keeps what the first one found; with nothing
    // found, it can't say "nothing open": let the app offer Try again.
    // (Nothing found includes "only places already shown": the extra search
    // might have found new ones.)
    if (more) {
      const have = new Set(found.map((r) => r.placeId));
      altGoogle = more.results.length;
      altClosed = more.justClosed;
      const added = wanted(more.results).filter((r) => !have.has(r.placeId));
      for (const r of added) altOnly.add(r.placeId);
      found = [...found, ...added];
    }
  }

  // A needed extra search that failed or had no time: with nothing new to
  // show, it can't say "nothing open" (or "no new places"): let the app
  // offer Try again. (Nothing new includes "only places already shown".)
  const incomplete = alt === "failed" || alt === "no-time";
  if (incomplete && fresh(found).length === 0) return json(502, { error: "Search failed. Try again." });
  let results = fresh(found);
  // Open places matched, but the guest has seen them all: say so, rather
  // than "nothing open matched".
  let noNewPlaces = results.length === 0 && found.length > 0;
  // Checked wants (TASK-012): what the guest needs, from the fixed list.
  const needs = intent.needs ?? [];
  // Nothing new, and Google says "no" for every place behind that claim: an
  // older app would say "you've seen every open match" about places that are
  // not matches. It gets Try again; the current app says only "no new matches
  // found".
  if (noNewPlaces && !input.closestOk && needs.length > 0 && found.every((r) => denied(r, needs))) {
    return json(502, { error: "Search failed. Try again." });
  }
  // Nothing new, and some of what was seen came only from the extra search,
  // which nobody judged against this craving: an older app would say "you've
  // seen every open match". It gets Try again; the current app says only
  // "no new matches found".
  if (results.length === 0 && !input.closestOk && found.some((r) => altOnly.has(r.placeId))) {
    return json(502, { error: "Search failed. Try again." });
  }
  // Google found open places, but all were names the guest left out: this
  // search saw only that page, so it can't say "nothing open nearby". An app
  // that knows "closest results" also reads "no new matches" right; an older
  // one gets Try again. (Cheaper / Closer say "couldn't find" either way.)
  if (results.length === 0 && found.length === 0 && answer.results.length + altGoogle > 0 && relativeTo === null) {
    if (!input.closestOk) return json(502, { error: "Search failed. Try again." });
    noNewPlaces = true;
  }

  // A place Google says "no" for something the guest needs is not a match,
  // whatever Gemini thinks of it. "Google doesn't say" never hides a place.
  // When every open place here is a "no", they are shown as the closest
  // places, not as matches (below).
  let needsDenied = false;
  // The first search's places set aside here: still the closest places if
  // nothing else can be shown (see "Without a usable judgement" below).
  let deniedFirst: RestaurantResult[] = [];
  if (needs.length > 0 && results.some((r) => denied(r, needs))) {
    const kept = results.filter((r) => !denied(r, needs));
    if (kept.length > 0) {
      deniedFirst = results.filter((r) => denied(r, needs) && !altOnly.has(r.placeId));
      results = kept;
    } else needsDenied = true;
  }

  let judging = "skipped";
  let judged = false;
  let matched = true;
  if (needsDenied) {
    // As when nothing fits: the closest places, said as such; an app that
    // can't say so gets Try again; with places already shown left out, the
    // claim is "no new places".
    matched = false;
    judging = "needs-denied";
    // The extra search that might have found a place Google says yes for
    // failed or had no time: "Try again", not "these are the closest" or
    // "no new places" (as when nothing fits after a failed extra search).
    if (incomplete) return json(502, { error: "Search failed. Try again." });
    if (!input.closestOk) return json(502, { error: "Search failed. Try again." });
    if (seenSome()) results = [];
  }
  // 3. Judge, only if Gemini understood the craving and there is time. It
  //    sees Places data (and Google's own summaries and review snippets)
  //    under refs we choose, and returns a fit and an order. It can hide a
  //    place ("none") or reorder, never add one; if it fails, code order stays.
  //    Refused by the day's Gemini ceiling (or the counter can't be checked):
  //    no Gemini call, and the search goes on as when the judge fails.
  // Every place a "no" (TASK-012): nothing to judge, they are the closest
  // places as they are. Unless some came only from the extra search: its
  // looser query needs the judge before any of them is shown, even as "the
  // closest"; without a judgement those are dropped below, as always.
  const needsJudge = !needsDenied || results.some((r) => altOnly.has(r.placeId));
  const mayJudge = gemini && understood && needsJudge && results.length > 0 && left() >= MIN_CURATE_MS &&
    (await enforce(env.quota, req, "places-search", { clientCost: 0, daily: { gemini: 1 } })) === null;
  if (gemini && mayJudge) {
    const candidates: Candidate[] = results.map((r, i) => ({
      ref: `c${i + 1}`,
      name: r.name,
      cuisine: r.cuisine,
      priceLevel: r.priceLevel,
      rating: r.rating,
      distanceMeters: r.distanceMeters,
      types: r.types ?? [],
      summary: r.evidence?.summary ?? null,
      reviews: r.evidence?.reviews ?? [],
    }));
    const judgement = await judge(gemini, intent, candidates, Math.max(left() - 500, MIN_DISPATCH_MS));
    judging = judgement ? "ok" : "fallback";
    judged = judgement !== null;
    if (judgement) {
      const byRef = new Map(candidates.map((c, i) => [c.ref, results[i]]));
      const fitting = judgement.filter((j) => j.fit !== "none");
      if (fitting.length === 0 && incomplete) {
        // Nothing here fits, but the extra search that might have found a
        // fit failed: "Try again", not "nothing open fits".
        return json(502, { error: "Search failed. Try again." });
      }
      if (fitting.length > 0) {
        // The fit label (never Google's text) goes with each place, so the
        // golden set can check it; the app doesn't show it. Kept in Places
        // order, not Gemini's: fitOrder sorts them below, and places it can't
        // tell apart stay in Google's order (TASK-007).
        const fitOf = new Map(fitting.map((j) => [j.ref, j.fit as "strong" | "partial"]));
        results = candidates.flatMap((c) => {
          const fit = fitOf.get(c.ref);
          return fit ? [{ ...byRef.get(c.ref)!, fit }] : [];
        });
      } else {
        // Nothing fits: show the closest places in code order, and say so;
        // an app that can't say so gets none (it would show them as matches).
        // When places already shown were left out, the judge saw only the new
        // ones, so the claim is "no new places", not "nothing nearby fits".
        matched = false;
        // Every place was a "no" for a need already: that stays the reason.
        if (!needsDenied) judging = "none-fit";
        // An older app can't say "closest results" and would read an empty
        // list as "nothing open nearby" (or "you've seen every open match"),
        // which the judge can't claim (it saw only what Google returned, maybe
        // at one price, and not the places already shown): Try again instead.
        if (!input.closestOk) return json(502, { error: "Search failed. Try again." });
        if (seenSome()) results = [];
        // With needs checked (TASK-012), an extra-search place the judge
        // found irrelevant is never "the closest": it is neither what the
        // first search found nor a fit. The first search's places stay; if
        // none are left, the ones the needs check set aside (Google says no)
        // are the closest; with none of those either, the answer is the
        // plain "this search found no open match".
        else if (needs.length > 0) {
          const first = results.filter((r) => !altOnly.has(r.placeId));
          results = first.length > 0 ? first : deniedFirst;
        }
      }
    }
  }

  // Without a usable judgement, the extra search's places weren't checked
  // against the craving (its query is looser): keep only the first search's.
  // If only the extra search found any, "Try again" rather than an unchecked pick.
  if (!judged && altOnly.size > 0) {
    const first = results.filter((r) => !altOnly.has(r.placeId));
    if (first.length === 0 && results.length > 0) {
      // Only unjudged places of the extra search are left. If the needs check
      // set the first search's places aside (Google says no), both searches
      // worked and those are the closest places, said as such (TASK-012);
      // an app that can't say so, or no such places: Try again.
      if (deniedFirst.length === 0 || !input.closestOk) return json(502, { error: "Search failed. Try again." });
      matched = false;
      judging = "needs-denied";
      results = seenSome() ? [] : deniedFirst;
    } else results = first;
  }

  // With a judgement, Gemini has said what fits and code orders it the same
  // way every time (TASK-007): strong fits, then partial, nearest first.
  // Without one (skipped or Gemini failed), code orders: the cuisine asked
  // for first, then the price asked for (or the distance for "near"); Places
  // order within. When nothing fit, the app says "these are the closest
  // matches": the cuisine asked for, then the nearest.
  if (!matched) results = closestOrder(results, intent);
  else if (judging === "ok") results = fitOrder(results, intent);
  else results = codeOrder(results, intent);

  // Outcomes only (no craving, intent, places or review text), to see how Gemini is doing.
  console.log("places-search: understand", input.understoodIntent ? "given" : gemini ? (understood ? "ok" : "fallback") : "off", "price", price, "alt", alt, "excluded", excluded.size, "judge", judging, "needs", needs.length, "results", results.length);

  // Nothing cheaper / closer: say that, not "nothing open". If a cheaper or
  // closer place was found but already shown, it's "no new places" instead.
  if (relativeTo && results.length === 0) {
    const betterSeen = found.some((r) => excluded.has(r.placeId) && relative(r));
    // `compared` tells the app this server checked the card (an older one ignores `than`).
    return json(200, betterSeen ? { results: [], intent, noNewPlaces: true, compared: true } : { results: [], intent, nothing: relativeTo, compared: true });
  }

  // 4. Explain, from Places facts only.
  // The needs check is worded here, from Google's fields (TASK-012).
  results = results.map((full) => {
    const { types: _types, evidence: _evidence, attributes: _attributes, ...r } = full;
    return {
      ...r,
      reasons: reasonsFor(r, intent.priceLevels),
      ...(needs.length > 0 ? { checked: checkNeeds(full, needs) } : {}),
    };
  });
  // Nothing new fit, and the guest has seen others (see the judge step).
  if (!matched && results.length === 0 && seenSome()) noNewPlaces = true;
  // The server's clock, so the app can correct a slow phone clock for hours.
  const answerBody: Record<string, unknown> = { results, intent, serverTime: new Date(now()).toISOString() };
  if (relativeTo) answerBody.compared = true;
  if (noNewPlaces) answerBody.noNewPlaces = true;
  // Nothing to show, but Google's open matches closed while we worked: the
  // app says "out of date, search again", not "nothing open matched".
  else if (results.length === 0 && answer.justClosed + altClosed > 0) answerBody.closedInFlight = true;
  if (!matched && results.length > 0) answerBody.matched = false;
  return json(200, answerBody);
}

/** Nothing fit: the cuisine the intent names first, then nearest, then best rated. */
export function closestOrder(results: RestaurantResult[], intent: Intent): RestaurantResult[] {
  const type = intent.includedType;
  const hasType = (r: RestaurantResult) => (type && (r.types ?? []).includes(type) ? 0 : 1);
  // A place Google says "no" for a need comes after one it doesn't (TASK-012).
  const needs = intent.needs ?? [];
  const no = (r: RestaurantResult) => (denied(r, needs) ? 1 : 0);
  return [...results].sort((a, b) =>
    hasType(a) - hasType(b) || no(a) - no(b) || a.distanceMeters - b.distanceMeters || (b.rating ?? 0) - (a.rating ?? 0)
  );
}

/**
 * The places the judge kept (TASK-007): strong fits, then partial. Within
 * each, the price asked for first (as [priceFirst]: a "cheap" craving whose
 * price filter was relaxed doesn't open on a pricier place), then the
 * nearest, then the best rated. When the guest asked for the best rated,
 * rating comes before distance. Before the price: the places where Google
 * confirms more of what the guest needs (TASK-012). Gemini decides what fits; this decides the
 * order, the same for the same places every time.
 */
export function fitOrder(results: RestaurantResult[], intent: Intent): RestaurantResult[] {
  const group = (r: RestaurantResult) => (r.fit === "partial" ? 1 : 0);
  const levels = intent.priceLevels;
  const price = (r: RestaurantResult) =>
    levels.length === 0 ? 0 : r.priceLevel === null ? 1 : levels.includes(r.priceLevel) ? 0 : 2;
  // No rating sorts after any rating.
  const rating = (r: RestaurantResult) => r.rating ?? -1;
  const byRating = intent.sort === "rating";
  // More of the guest's needs confirmed by Google first (TASK-012).
  const needs = intent.needs ?? [];
  return [...results].sort((a, b) =>
    group(a) - group(b) ||
    confirmed(b, needs) - confirmed(a, needs) ||
    price(a) - price(b) ||
    (byRating ? rating(b) - rating(a) : 0) ||
    a.distanceMeters - b.distanceMeters ||
    rating(b) - rating(a)
  );
}

/** The cuisine the intent names first, then [priceFirst]; stable, so Places order holds within. */
export function codeOrder(results: RestaurantResult[], intent: Intent): RestaurantResult[] {
  const ordered = priceFirst(results, intent.priceLevels, intent.distance === "near");
  const type = intent.includedType;
  const needs = intent.needs ?? [];
  if (!type && needs.length === 0) return ordered;
  const hasType = (r: RestaurantResult) => (type && !(r.types ?? []).includes(type) ? 1 : 0);
  // Then the places where Google confirms more of what the guest needs (TASK-012).
  return [...ordered].sort((a, b) => hasType(a) - hasType(b) || confirmed(b, needs) - confirmed(a, needs));
}

/**
 * Places in the wanted price levels first, then places with no price, then
 * the rest; Places order within each group. No levels wanted: unchanged.
 */
export function priceFirst(results: RestaurantResult[], priceLevels: number[], nearFirst = false): RestaurantResult[] {
  if (priceLevels.length === 0 && !nearFirst) return results;
  const rank = (r: RestaurantResult) =>
    priceLevels.length === 0 ? 0 : r.priceLevel === null ? 1 : priceLevels.includes(r.priceLevel) ? 0 : 2;
  // Array.prototype.sort is stable, so Places order holds within a group.
  // Closer: distance first, price only breaks ties.
  if (nearFirst) return [...results].sort((a, b) => a.distanceMeters - b.distanceMeters || rank(a) - rank(b));
  return [...results].sort((a, b) => rank(a) - rank(b));
}

/**
 * A refine when Gemini didn't answer: the previous filters, with the app's
 * own chips applied in code ("cheaper" moves below the previous lowest
 * price, "closer" means near), so they still work while Gemini is down.
 */
export function fallbackRefine(previous: Intent, input: SearchInput): Intent | null {
  const word = input.query.trim().toLowerCase();
  if (word === "cheaper") {
    const lowest = previous.priceLevels.length > 0 ? Math.min(...previous.priceLevels) : null;
    const priceLevels = lowest === null ? [1, 2] : lowest <= 1 ? [1] : Array.from({ length: lowest - 1 }, (_, i) => i + 1);
    return { ...previous, priceLevels };
  }
  if (word === "closer") return { ...previous, distance: "near" };
  // New words Gemini didn't read could undo a name the guest left out ("Dave's
  // is fine after all"): without Gemini, that can't be told apart, so
  // "Try again" (null) rather than keep or drop the exclusion (TASK-006).
  if ((previous.excludeNames ?? []).length > 0) return null;
  // The previous craving's other search texts no longer describe this
  // search, so they are dropped.
  const { altQueries: _stale, ...kept } = previous;
  return { ...kept, textQuery: fallbackText(input) };
}

/** The search text when Gemini didn't answer: the craving, or the previous text plus the refinement. */
export function fallbackText(input: SearchInput): string {
  if (!input.previousIntent) return input.query;
  const room = MAX_QUERY_LENGTH - input.query.length - 1;
  if (room <= 0) return input.query;
  return `${input.previousIntent.textQuery.slice(0, room).trim()} ${input.query}`;
}

/**
 * "Why this pick", from facts Places gave for this place only. Fixed labels
 * in code: the model can't add, word or influence them (it never decides
 * what the guest "asked for" on the card).
 */
/**
 * Reasons from Places facts only. Budget-friendly only when the guest asked
 * for a price range and this price is inside it ([requested] is the search's
 * own intent, kept even when a relaxed retry dropped the price filter), so a
 * price is never a reason the guest didn't ask for (ADR 0005).
 */
export function reasonsFor(r: RestaurantResult, requested: number[] = []): string[] {
  const reasons: string[] = [];
  if (r.priceLevel !== null && r.priceLevel <= 1 && requested.includes(r.priceLevel)) reasons.push("Budget-friendly");
  if (r.distanceMeters <= NEAR_M) reasons.push("Close by");
  if (r.rating !== null && r.rating >= HIGHLY_RATED) reasons.push("Highly rated");
  return reasons;
}

/** One Places call. Returns null on any upstream failure. */
async function searchPlaces(
  input: SearchInput,
  intent: Intent,
  placesKey: string,
  fetchFn: FetchFn,
  timeoutMs: number,
  withPrice: boolean,
): Promise<{ results: RestaurantResult[]; justClosed: number; googleEmpty: boolean } | null> {
  if (timeoutMs <= 0) return null;
  let upstream: Response;
  try {
    upstream = await fetchFn(PLACES_URL, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Goog-Api-Key": placesKey,
        "X-Goog-FieldMask": FIELD_MASK,
      },
      body: JSON.stringify(buildRequestBody(input, intent, withPrice)),
      signal: AbortSignal.timeout(timeoutMs),
      // A redirect could replay the craving and location elsewhere: fail instead.
      redirect: "error",
    });
  } catch (e) {
    // Never log the query or location: they are the user's data.
    console.error("places-search: upstream request failed", (e as Error)?.name);
    return null;
  }
  if (!upstream.ok) {
    console.error("places-search: upstream status", upstream.status);
    return null;
  }
  try {
    const data = await upstream.json();
    // Google's empty answer is {} or { places: [] }; anything else malformed
    // is a failure, so it can't pass for "nothing found" or cause a retry.
    if (typeof data !== "object" || data === null || Array.isArray(data)) throw new Error("not an object");
    const raw = (data as { places?: unknown }).places;
    // Empty is exactly {} or { places: [] }: an object with other keys and no
    // places (an error envelope) is a failure, and so is any entry that isn't
    // an object.
    if ("error" in data) throw new Error("error envelope");
    if ((raw === undefined || (Array.isArray(raw) && raw.length === 0)) && Object.keys(data).some((k) => k !== "places")) {
      throw new Error("unexpected empty shape");
    }
    if (raw !== undefined && !Array.isArray(raw)) throw new Error("places is not a list");
    if (Array.isArray(raw) && raw.some((p) => typeof p !== "object" || p === null || Array.isArray(p))) throw new Error("bad entry");
    const counts = { justClosed: 0 };
    const results = mapPlaces(data, input, undefined, counts);
    return { results, justClosed: counts.justClosed, googleEmpty: raw === undefined || raw.length === 0 };
  } catch {
    console.error("places-search: upstream returned invalid JSON");
    return null;
  }
}
