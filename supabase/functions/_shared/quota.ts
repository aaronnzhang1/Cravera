// Rate limits and daily ceilings for the Edge Functions (v0.4 step 2).
//
// Every function asks here before its first Google or Gemini call:
//   1. the caller's own limit for that function (ten-minute windows), then
//   2. the day's ceiling for each Google API it is about to call.
// A function asks again, for the ceiling only, before a later call to another
// API. Refused: 429, and that upstream call is not made. If the counter can't be
// checked (not configured, database down, slow), nothing is called either:
// 503, and the app offers "Try again". The counting is one database function,
// public.consume_quota, which only the service role may call.
//
// The caller is known by a keyed hash of their network address. The address
// itself is never stored or logged.

export type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

export type FunctionName = "places-search" | "place-details" | "place-photo" | "saved-places" | "place-suggest";
export type DailyBucket = "places.searchText" | "places.getPlace" | "places.getPhoto" | "places.autocomplete" | "places.pick" | "gemini";

/** Ten minutes: the window for a caller's own limit. */
export const CLIENT_WINDOW_SECONDS = 600;

/**
 * What one caller may spend on a function in ten minutes. A search is two
 * requests (understand, then search), so 60 is 30 searches. Saved places
 * counts one per place looked up (up to 50 a list).
 */
export const CLIENT_LIMITS: Record<FunctionName, number> = {
  "places-search": 60,
  "place-details": 60,
  "place-photo": 120,
  "saved-places": 150,
  // Suggestions arrive as the guest types (the app waits for a pause), plus one lookup for the pick.
  "place-suggest": 120,
};

/**
 * Calls a day, for everyone together, per Google API. Each sits below
 * Google's own quota for that API (250 a day while testing, BACKLOG.md), so
 * Cravera refuses calmly before Google does. Calls are charged as they are
 * about to be made, so the count is never under the real number.
 */
export const DAILY_LIMITS: Record<DailyBucket, number> = {
  "places.searchText": 225,
  "places.getPlace": 225,
  "places.getPhoto": 225,
  // Autocomplete has 10,000 free requests a month (Google's price list,
  // checked 2026-11-29): 300 a day stays inside that.
  "places.autocomplete": 300,
  // Looking up a picked suggestion is a Place Details call, so it also counts
  // against "places.getPlace". This smaller cap of its own, and PICKS_LEAVE
  // below, keep address picks from using up what restaurant cards and saved
  // places need.
  "places.pick": 50,
  "gemini": 1000,
};

/**
 * The last Place Details calls of a day are kept for restaurant cards and
 * saved places: an address pick is refused once the count is this close to
 * the ceiling.
 */
export const PICKS_LEAVE = 50;

/** Google's daily quotas reset at midnight Pacific time. */
export const DAILY_TIMEZONE = "America/Los_Angeles";

const RPC_TIMEOUT_MS = 1500;

export interface Charges {
  /**
   * Units against the caller's own limit: 1 unless the request is worth more,
   * 0 when it was already counted (a later check in the same request).
   */
  clientCost?: number;
  /** The calls about to be made to each API. */
  daily: Partial<Record<DailyBucket, number>>;
  /**
   * Units of a ceiling this request may not use: it is refused once the day's
   * count is within that many of the limit. Keeps a less important kind of
   * call from taking the last of a ceiling it shares with a more important one.
   */
  leave?: Partial<Record<DailyBucket, number>>;
}

export interface Quota {
  /** Null: go ahead. Otherwise the answer to send; no upstream call may follow. */
  check(req: Request, fn: FunctionName, charges: Charges): Promise<Response | null>;
}

export interface QuotaEnv {
  supabaseUrl: string | undefined;
  secretKeys: string | undefined;
  /** RATE_LIMIT_SALT: a secret, so hashes can't be matched back to addresses. */
  salt: string | undefined;
}

function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", ...headers } });
}

/** The answer when the counter can't be checked. Nothing upstream is called. */
export function unavailable(): Response {
  return json(503, { error: "Not available right now. Try again." });
}

function tooMany(limit: "client" | "daily"): Response {
  return limit === "client"
    ? json(429, { error: "Too many requests. Try again in a few minutes.", limit }, { "Retry-After": String(CLIENT_WINDOW_SECONDS) })
    : json(429, { error: "Cravera has reached today's limit. Try again tomorrow.", limit });
}

/**
 * Whether an answer from [Quota.check] is a day's ceiling being reached, as
 * opposed to the caller's own limit or a counter that couldn't be asked.
 */
export async function isDailyRefusal(refused: Response): Promise<boolean> {
  if (refused.status !== 429) return false;
  try {
    return ((await refused.clone().json()) as { limit?: unknown })?.limit === "daily";
  } catch {
    return false;
  }
}

/**
 * Asks the function's quota, failing closed when there is none: a function
 * that was started without one makes no upstream call.
 */
export function enforce(quota: Quota | undefined, req: Request, fn: FunctionName, charges: Charges): Promise<Response | null> {
  if (!quota) {
    console.error(`${fn}: no quota is configured`);
    return Promise.resolve(unavailable());
  }
  return quota.check(req, fn, charges);
}

/** SUPABASE_SECRET_KEYS is a JSON object or array of keys, or one plain key. */
function firstSecret(raw: string | undefined): string | null {
  if (!raw) return null;
  let values: unknown[];
  try {
    const parsed = JSON.parse(raw);
    values = Array.isArray(parsed) ? parsed : typeof parsed === "object" && parsed ? Object.values(parsed) : [parsed];
  } catch {
    values = [raw.trim()];
  }
  const key = values.find((v): v is string => typeof v === "string" && v.length > 0);
  return key ?? null;
}

const IPV4 = /^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$/;

/**
 * The address to count a caller by, or "unknown". IPv4 as is. IPv6 by its
 * /64, because one connection owns a whole /64 and could otherwise use a new
 * address for every request. Anything that isn't an address is "unknown", so
 * a made-up header value can't mint a fresh identity: those callers share one count.
 */
export function addressKey(raw: string | null | undefined): string {
  let a = (raw ?? "").trim().toLowerCase();
  if (a.startsWith("[")) a = a.slice(1, a.indexOf("]") === -1 ? undefined : a.indexOf("]"));
  if (IPV4.test(a)) return a;
  const zone = a.indexOf("%");
  if (zone !== -1) a = a.slice(0, zone);
  if (!/^[0-9a-f:.]{2,45}$/.test(a) || !a.includes(":")) return "unknown";
  // An IPv4 address written inside IPv6 (::ffff:192.0.2.1) is that IPv4 address.
  const lastColon = a.lastIndexOf(":");
  const tail = a.slice(lastColon + 1);
  if (tail.includes(".")) {
    if (!IPV4.test(tail) || !/^(::ffff:|0{0,4}(:0{0,4}){4}:ffff:)$/.test(a.slice(0, lastColon + 1))) return "unknown";
    return tail;
  }
  const halves = a.split("::");
  if (halves.length > 2) return "unknown";
  const head = halves[0] === "" ? [] : halves[0].split(":");
  const rest = halves.length === 2 ? (halves[1] === "" ? [] : halves[1].split(":")) : [];
  const missing = 8 - head.length - rest.length;
  if (halves.length === 1 ? missing !== 0 : missing < 1) return "unknown";
  const groups = [...head, ...Array<string>(halves.length === 2 ? missing : 0).fill("0"), ...rest];
  if (groups.length !== 8 || groups.some((g) => !/^[0-9a-f]{1,4}$/.test(g))) return "unknown";
  return groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, "")).join(":") + "::/64";
}

/**
 * The caller's address as the platform reports it. `cf-connecting-ip` is set
 * by the network edge and replaces anything the caller sent; without it, the
 * first entry of `x-forwarded-for`.
 */
export function callerAddress(req: Request): string {
  const edge = req.headers.get("cf-connecting-ip");
  if (edge && edge.trim()) return addressKey(edge);
  const forwarded = req.headers.get("x-forwarded-for") ?? "";
  return addressKey(forwarded.split(",")[0]);
}

/** HMAC-SHA256 of the address with the secret salt, as 32 hex characters. */
export async function hashedCaller(address: string, salt: string): Promise<string> {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", enc.encode(salt), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(address)));
  return Array.from(mac.slice(0, 16), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** The quota the deployed functions use: counters in the project's database. */
export function createQuota(env: QuotaEnv, fetchFn: FetchFn): Quota {
  const secret = firstSecret(env.secretKeys);
  const base = env.supabaseUrl?.replace(/\/+$/, "");
  const salt = env.salt;

  return {
    async check(req, fn, charges) {
      // A 16-character minimum keeps a forgotten or placeholder salt from passing.
      if (!base || !secret || !salt || salt.length < 16) {
        console.error(`${fn}: SUPABASE_URL, SUPABASE_SECRET_KEYS or RATE_LIMIT_SALT is not set`);
        return unavailable();
      }
      const clientCost = charges.clientCost ?? 1;
      const daily = (Object.entries(charges.daily) as [DailyBucket, number][]).filter(([, cost]) => cost !== 0);
      const whole = (n: number) => Number.isInteger(n) && n >= 0;
      // A check that charges nothing would be a way around the limits.
      if (!whole(clientCost) || daily.some(([, cost]) => !whole(cost)) || (clientCost === 0 && daily.length === 0)) {
        console.error(`${fn}: bad quota charges`);
        return unavailable();
      }

      // One call: the caller's own limit first (someone over it must not be
      // able to spend what everyone shares), then the day's ceilings, all or
      // nothing (a refused request must not use up another ceiling).
      const own = clientCost === 0 ? null : {
        bucket: `${fn}:client`,
        key: await hashedCaller(callerAddress(req), salt),
        limit: CLIENT_LIMITS[fn],
        window_seconds: CLIENT_WINDOW_SECONDS,
        cost: clientCost,
      };
      const leave = charges.leave ?? {};
      if (Object.values(leave).some((n) => !whole(n as number))) {
        console.error(`${fn}: bad quota charges`);
        return unavailable();
      }
      const shared = daily.map(([bucket, cost]) => ({
        bucket: `${bucket}:day`,
        limit: Math.max(0, DAILY_LIMITS[bucket] - (leave[bucket] ?? 0)),
        window_seconds: 86400,
        cost,
        timezone: DAILY_TIMEZONE,
      }));
      let answer: unknown;
      try {
        const res = await fetchFn(`${base}/rest/v1/rpc/consume_quota`, {
          method: "POST",
          headers: { "Content-Type": "application/json", apikey: secret, Authorization: `Bearer ${secret}` },
          body: JSON.stringify({ p_own: own, p_shared: shared }),
          signal: AbortSignal.timeout(RPC_TIMEOUT_MS),
        });
        if (!res.ok) {
          console.error("quota: counter status", res.status);
          return unavailable();
        }
        answer = await res.json();
      } catch (e) {
        console.error("quota: counter failed", (e as Error)?.name);
        return unavailable();
      }
      // Only an explicit yes lets a request through.
      const a = (typeof answer === "object" && answer !== null ? answer : {}) as { ok?: unknown; bucket?: unknown };
      if (a.ok === true) return null;
      // A no counts only when it names a limit this check asked about: any
      // other answer is a counter that can't be trusted, not a limit reached.
      const byCaller = own !== null && a.bucket === own.bucket;
      const byCeiling = shared.some((c) => c.bucket === a.bucket);
      if (a.ok !== false || !(byCaller || byCeiling)) {
        console.error("quota: unexpected counter answer");
        return unavailable();
      }
      console.log(`${fn}: refused,`, byCaller ? "caller limit" : `daily ceiling ${a.bucket}`);
      return tooMany(byCaller ? "client" : "daily");
    },
  };
}
