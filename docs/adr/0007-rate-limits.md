# 0007 · Rate limits and daily ceilings in the Edge Functions

- **Status:** Accepted (maintainer, 2026-11-29: shown the limits and the two accepted risks below with a recommendation to accept them, he answered "run it for me and go"; the numbers are still his to change)
- **Date:** 2026-11-29

## Context

`places-search`, `place-details`, `place-photo` and `saved-places` call Google Places and Gemini with Cravera's keys, and anyone holding the publishable key (it ships in the app) can call them. Nothing stopped one caller, or everyone together, from running up Google's bill or using up its daily quota. This is a release gate (BACKLOG.md).

## Decision

Before each Google or Gemini call, a function asks one database function, `public.consume_quota`, through `_shared/quota.ts`:

1. **The caller's own limit**, per function, in ten-minute windows: 60 requests for `places-search` (30 searches: the app sends "understand", then "search"), 60 for `place-details`, 120 for `place-photo`, 150 place lookups for `saved-places`, 120 for `place-suggest` (TASK-009a: suggestions as the guest types, and the lookup of the pick).
2. **A ceiling per Google API per day**, for everyone together: 225 each for Text Search, Place Details and Place Photo (Google's own quota is 250 a day while testing), 300 for Autocomplete (10,000 a month are free, Google's price list on 2026-11-29), 1,000 for Gemini. Looking up a picked suggestion is a Place Details call: it counts against that ceiling and against one of its own, 50 a day, and it is refused once the Place Details count is within 50 of its ceiling, so address picks can neither use up what restaurant cards and saved places need nor take the day's last calls from them. The day is Pacific time, as Google's quotas are.

Over a limit: `429`, with `limit: "client"` or `"daily"`, and nothing upstream is called. The app says "wait a few minutes" or "try again tomorrow".

- **Fail closed.** No salt, no secret key, the database down, slow (1.5 s) or answering anything but `true`/`false`: `503`, and nothing upstream is called. A function started without a quota at all does the same.
- **The caller's limit is counted first**, so someone over their own limit can't spend the ceiling everyone shares. **The ceilings named in one check are all or nothing**, so a refused request can't use up another API's ceiling. Both happen inside the one database call.
- **A call is charged just before it is made**, so a request that calls nothing spends nothing (no time left, an invalid request, an answer known without Google). A search asks up to three times: the caller with the Gemini call that reads the craving; then Text Search, where it reserves both calls it may make (one for Cheaper / Closer); then Gemini again for the judge. Saved places are charged one lookup at a time, as each starts, so a list is never charged for lookups its deadline stops. A call that has been counted is always made, even if the request's time ran out while the counter was asked. The count is never under Google's; it can be a little over (a reserved second Text Search call that wasn't needed; a saved-place lookup cancelled in the instant its deadline passes, at most one per worker).
- **When only Gemini's ceiling is reached, the request goes on without Gemini** (the guest's own words instead of a read craving; no judge; the template take on a card), as it already does when Gemini fails: search must not stop for the day while Places has room. A request is refused for the caller's own limit, a Places ceiling, or a counter that can't be checked when the request starts or before a Places call. Before an optional Gemini call later in a request (the judge, Cravera's take), any refusal, a counter that can't be checked included, means that call is not made and the request goes on: the caller and the Places call were already checked, the Places call is already paid for, and this is what happens when Gemini itself fails.
- **Who the caller is:** a keyed hash (HMAC-SHA256 with the secret `RATE_LIMIT_SALT`) of the network address the platform reports. IPv6 is counted by its /64. The address itself is never stored or logged. A value that isn't an address shares one "unknown" count.
- **Only the service role may count.** `consume_quota` is in `public` because the Data API must reach it, so it refuses every role but `service_role` in its first statement and runs with the caller's rights; the table has row level security, no policy and no grant for `anon` or `authenticated`. Execute is deliberately not revoked: calling a function whose execute is revoked crashes supabase/postgres 17.6.1.111 (BACKLOG.md, platform facts), and this function is reachable from outside.

## Alternatives

- **Charge a whole request up front, for the most calls it could make:** one round trip, but a caller could then spend the shared Text Search ceiling with requests that never reach Google (review round 1 on #59). Rejected.
- **Supabase's or Cloudflare's own rate limiting:** not available for Edge Functions on this plan, and it can't know a request's cost in Google calls.
- **Revoke execute and rely on privileges alone:** the usual way, ruled out by the crash above.

## Consequences

- `RATE_LIMIT_SALT` (16 characters or more) and the migration must be live **before** the functions that use them: a merge to `main` redeploys the functions about 30 s later, and without them every search answers 503.
- Everyone behind one address (an office, a campus, a mobile carrier's gateway) shares one caller's limit.
- One caller can still use up a day's ceiling (225 calls is under two hours at 30 searches per ten minutes). A per-caller daily limit would stop that; not built.
- Checked on the hosted project (2026-11-29, a throwaway function that echoed the headers, deleted afterwards): the caller's real address arrives in `cf-connecting-ip`; a request that sends its own `CF-Connecting-IP` is refused by the network edge (403) before it reaches a function; a forged `X-Forwarded-For` is thrown away and replaced. `Forwarded` passes through as sent, and is not read.
- `delete-account` is not limited here: it calls neither Google nor Gemini, and needs a valid sign-in.
- Accepted, both on the safe side or inside the margin (review round 3 on #59; the fixes offered were reservation IDs with reconciliation, and expiry checks before every call):
  - If the database counts a charge but its answer is lost or arrives after 1.5 s, the function answers 503 and makes no call, and the unit stays counted. Only a failing or overloaded database does this; a ceiling is then reached early, which costs availability, never money.
  - A call counted just before Pacific midnight and made just after lands on Google's new day while Cravera's new-day count hasn't moved. Only calls in flight at midnight can do this. The gap between each ceiling and Google's quota (25) usually covers them, but nothing in the code bounds how many cross: a burst timed for midnight could pass it. Google's own quota then refuses the extra calls that day (the app shows "Search isn't working right now"), so spending is still capped; what is lost is Cravera's own calmer refusal.
- Changing a number is a code change in `_shared/quota.ts`, reviewed like any other.
