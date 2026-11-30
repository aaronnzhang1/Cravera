// The whole path against the local stack: a real handler, the real HTTP call
// and the real public.consume_quota. Google is faked. Skipped unless the local
// stack's address and secret key are given (never the hosted project's):
//
//   supabase start
//   QUOTA_LOCAL_URL=http://127.0.0.1:54321 QUOTA_LOCAL_SECRET=<SECRET_KEY from `supabase status`> \
//     node --test supabase/functions/_shared/quota.local.test.ts
//
// Each run uses its own salt (so its caller counts are its own) and empties
// the local photo ceiling for the day before it starts.
import { test } from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { CLIENT_LIMITS, createQuota } from "./quota.ts";
import { handle } from "../place-photo/logic.ts";

const url = process.env.QUOTA_LOCAL_URL;
const secret = process.env.QUOTA_LOCAL_SECRET;
const local = Boolean(url && secret && /^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?\/?$/.test(url));
const KEY = "sb_publishable_test_key";

test("the caller's limit over the real counter: every request up to it reaches Google, the next is refused, another caller is not", {
  skip: local ? false : "needs the local stack (QUOTA_LOCAL_URL, QUOTA_LOCAL_SECRET)",
}, async () => {
  const quota = createQuota({ supabaseUrl: url, secretKeys: secret, salt: randomBytes(16).toString("hex") }, fetch);
  let googleCalls = 0;
  const google = async () => {
    googleCalls++;
    return new Response(JSON.stringify({ photoUri: "https://lh3.googleusercontent.com/places/fake-photo=s800" }));
  };
  const photo = (address: string) =>
    handle(
      new Request("http://localhost/place-photo", {
        method: "POST",
        headers: { "Content-Type": "application/json", apikey: KEY, "x-forwarded-for": address },
        body: JSON.stringify({ photoName: "places/fake-place-1/photos/AbC_123-xyz" }),
      }),
      { placesKey: "fake-places-key", publishableKeys: KEY, quota },
      google,
    );

  // Start from an empty photo ceiling for today, so every run reaches the
  // caller's limit (an earlier run today would otherwise have spent it).
  // Only ever the local stack: `local` above allows no other address.
  const cleared = await fetch(`${url!.replace(/\/+$/, "")}/rest/v1/quota_counters?bucket=eq.places.getPhoto:day`, {
    method: "DELETE",
    headers: { apikey: secret!, Authorization: `Bearer ${secret}` },
  });
  assert.ok(cleared.ok, `could not reset the local photo ceiling (${cleared.status})`);

  const limit = CLIENT_LIMITS["place-photo"];
  for (let i = 1; i <= limit; i++) {
    const res = await photo("192.0.2.7");
    assert.equal(res.status, 200, `request ${i} of ${limit}`);
  }
  assert.equal(googleCalls, limit);

  const over = await photo("192.0.2.7");
  assert.equal(over.status, 429);
  assert.equal((await over.json()).limit, "client");
  assert.equal(googleCalls, limit, "Google was not called for the refused request");

  const other = await photo("192.0.2.8");
  assert.equal(other.status, 200, "another address has its own count");
  assert.equal(googleCalls, limit + 1, "and its request reached Google");
});
