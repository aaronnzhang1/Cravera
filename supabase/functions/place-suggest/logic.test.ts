// Run from the repo root: node --test supabase/functions/place-suggest/logic.test.ts
// Fictional data only. The network is faked; nothing calls Google.
import { test } from "node:test";
import assert from "node:assert/strict";
import { allowAll, refuseAll } from "../_shared/quota.testing.ts";
import { createQuota, DAILY_LIMITS, PICKS_LEAVE } from "../_shared/quota.ts";
import { AUTOCOMPLETE_URL, handle, mapSuggestions, RESOLVE_FIELDS, roughSpot, SUGGEST_FIELDS } from "./logic.ts";

const KEY = "sb_publishable_test_key";
const SESSION = "00000000-0000-4000-8000-000000000001";
const quota = allowAll();
const env = { placesKey: "fake-places-key", publishableKeys: JSON.stringify({ default: KEY }), quota };

function request(body: unknown, headers: Record<string, string> = { apikey: KEY }, method = "POST") {
  return new Request("http://localhost/place-suggest", {
    method,
    headers: { "Content-Type": "application/json", ...headers },
    body: method === "POST" ? (typeof body === "string" ? body : JSON.stringify(body)) : undefined,
  });
}

function fakeFetch(response: Response | Error) {
  const calls: { url: string; init: RequestInit }[] = [];
  const fn = async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    if (response instanceof Error) throw response;
    return response;
  };
  return { fn, calls };
}

const neverCalled = async () => {
  throw new Error("Google must not be called");
};

const prediction = (placeId: string, main: string, secondary?: string) => ({
  placePrediction: {
    placeId,
    structuredFormat: { mainText: { text: main }, ...(secondary ? { secondaryText: { text: secondary } } : {}) },
  },
});
const googleSuggestions = () =>
  new Response(JSON.stringify({ suggestions: [prediction("fake-place-1", "1 Example Street", "Exampleville, Testland"), prediction("fake-place-2", "Example Square")] }));

test("needs POST, the publishable key, a configured server, a JSON object and a session token, before any call", async () => {
  const ok = { input: "example", sessionToken: SESSION };
  assert.equal((await handle(request(null, { apikey: KEY }, "GET"), env, neverCalled)).status, 405);
  assert.equal((await handle(request(ok, {}), env, neverCalled)).status, 401);
  assert.equal((await handle(request(ok, { apikey: "sb_publishable_other" }), env, neverCalled)).status, 401);
  assert.equal((await handle(request(ok), { ...env, publishableKeys: undefined }, neverCalled)).status, 401);
  assert.equal((await handle(request(ok), { ...env, placesKey: undefined }, neverCalled)).status, 500);
  for (const bad of ["not json", "[]", "null", '"text"']) {
    assert.equal((await handle(request(bad), env, neverCalled)).status, 400, bad);
  }
  for (const sessionToken of [undefined, "", "short", "has spaces in it 1234567890", "x".repeat(65), "bad/slash/0123456789abcdef", 42]) {
    assert.equal((await handle(request({ input: "example", sessionToken }), env, neverCalled)).status, 400, String(sessionToken));
    assert.equal((await handle(request({ mode: "resolve", placeId: "fake-place-1", sessionToken }), env, neverCalled)).status, 400);
  }
});

test("suggest: 3 to 120 characters, or nothing is asked", async () => {
  for (const input of [undefined, "", "ab", "  ab  ", "x".repeat(121), 42, ["example"]]) {
    assert.equal((await handle(request({ input, sessionToken: SESSION }), env, neverCalled)).status, 400, String(input));
  }
});

test("suggest: Google is asked for place suggestions only, with the session token and the key in a header", async () => {
  const { fn, calls } = fakeFetch(googleSuggestions());
  const res = await handle(request({ input: "  1 example st ", sessionToken: SESSION }), env, fn);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    suggestions: [
      { placeId: "fake-place-1", title: "1 Example Street", subtitle: "Exampleville, Testland" },
      { placeId: "fake-place-2", title: "Example Square", subtitle: null },
    ],
  });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, AUTOCOMPLETE_URL);
  const headers = calls[0].init.headers as Record<string, string>;
  assert.equal(headers["X-Goog-Api-Key"], "fake-places-key");
  assert.equal(headers["X-Goog-FieldMask"], SUGGEST_FIELDS);
  assert.equal(calls[0].init.redirect, "error");
  assert.deepEqual(JSON.parse(String(calls[0].init.body)), { input: "1 example st", sessionToken: SESSION }, "no location unless one is sent");
  assert.ok(!calls[0].url.includes("fake-places-key"));
});

test("suggest: Google gets only a rough spot (about 10 km), never the exact location", async () => {
  const { fn, calls } = fakeFetch(googleSuggestions());
  await handle(request({ input: "example", sessionToken: SESSION, near: { latitude: 37.774929, longitude: -122.419416 } }), env, fn);
  const sent = String(calls[0].init.body);
  assert.deepEqual(JSON.parse(sent).locationBias, { circle: { center: { latitude: 37.8, longitude: -122.4 }, radius: 50000 } });
  assert.ok(!sent.includes("37.77") && !sent.includes("122.41"));
  assert.deepEqual(roughSpot({ latitude: -33.86882, longitude: 151.20929 }), { latitude: -33.9, longitude: 151.2 });
  for (const bad of [null, undefined, {}, { latitude: "37", longitude: -122 }, { latitude: 91, longitude: 0 }, { latitude: 0, longitude: 181 }, { latitude: NaN, longitude: 0 }]) {
    assert.equal(roughSpot(bad), null);
  }
});

test("mapping: only well-formed place suggestions, each once, five at most, text trimmed and capped", () => {
  assert.deepEqual(mapSuggestions(null), []);
  assert.deepEqual(mapSuggestions({ suggestions: "nope" }), []);
  const many = Array.from({ length: 8 }, (_, i) => prediction(`fake-place-${i}`, `Place ${i}`));
  assert.equal(mapSuggestions({ suggestions: many }).length, 5);
  assert.deepEqual(
    mapSuggestions({
      suggestions: [
        { queryPrediction: { text: { text: "pizza near me" } } },
        prediction("bad id!", "Bad"),
        prediction("fake-place-1", "   "),
        prediction("fake-place-2", "  Example Square\n"),
        prediction("fake-place-2", "Example Square again"),
        { placePrediction: { placeId: 7 } },
      ],
    }).map((s) => s.placeId),
    ["fake-place-2"],
  );
  const long = mapSuggestions({ suggestions: [prediction("fake-place-2", "  Example Square\n", "x".repeat(400))] })[0];
  assert.equal(long.title, "Example Square", "trimmed");
  assert.equal(long.subtitle?.length, 150, "and capped");
});

test("suggest: any Google failure is 502, and what was typed is never logged", async () => {
  const logged: unknown[] = [];
  const orig = { error: console.error, log: console.log };
  console.error = (...a: unknown[]) => logged.push(...a);
  console.log = (...a: unknown[]) => logged.push(...a);
  try {
    for (const upstream of [new Error("boom"), new Response("", { status: 500 }), new Response("", { status: 403 }), new Response("<html>", { status: 200 })]) {
      const res = await handle(request({ input: "secret fictional address", sessionToken: SESSION }), env, fakeFetch(upstream).fn);
      assert.equal(res.status, 502);
      assert.deepEqual(await res.json(), { error: "Suggestions unavailable." });
    }
  } finally {
    console.error = orig.error;
    console.log = orig.log;
  }
  assert.ok(logged.length > 0);
  assert.ok(!JSON.stringify(logged).includes("secret fictional"));
});

test("resolve: only a real place ID, and only its location and address are asked for, ending the session", async () => {
  for (const placeId of [undefined, "", "../etc/passwd", "a b", "x".repeat(301), 5]) {
    assert.equal((await handle(request({ mode: "resolve", placeId, sessionToken: SESSION }), env, neverCalled)).status, 400, String(placeId));
  }
  const { fn, calls } = fakeFetch(new Response(JSON.stringify({
    location: { latitude: 37.7749, longitude: -122.4194 },
    formattedAddress: "1 Example Street, Exampleville, Testland",
    displayName: { text: "must not be passed on" },
  })));
  const res = await handle(request({ mode: "resolve", placeId: "fake-place-1", sessionToken: SESSION }), env, fn);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { latitude: 37.7749, longitude: -122.4194, address: "1 Example Street, Exampleville, Testland" });
  assert.equal(calls[0].url, `https://places.googleapis.com/v1/places/fake-place-1?sessionToken=${SESSION}`);
  const headers = calls[0].init.headers as Record<string, string>;
  assert.equal(headers["X-Goog-FieldMask"], RESOLVE_FIELDS);
  assert.equal(RESOLVE_FIELDS, "location,formattedAddress", "Essentials fields only: a name or rating would be a dearer request");
  assert.equal(calls[0].init.method, "GET");
});

test("resolve: not found is 404; a failure or an answer without a usable location is 502", async () => {
  const ask = (upstream: Response | Error) => handle(request({ mode: "resolve", placeId: "fake-place-1", sessionToken: SESSION }), env, fakeFetch(upstream).fn);
  assert.equal((await ask(new Response("", { status: 404 }))).status, 404);
  assert.equal((await ask(new Error("boom"))).status, 502);
  assert.equal((await ask(new Response("", { status: 500 }))).status, 502);
  assert.equal((await ask(new Response("not json"))).status, 502);
  for (const location of [undefined, {}, { latitude: "37", longitude: -122 }, { latitude: 95, longitude: 0 }, { latitude: 0, longitude: 200 }]) {
    assert.equal((await ask(new Response(JSON.stringify({ location, formattedAddress: "x" })))).status, 502);
  }
  const noAddress = await ask(new Response(JSON.stringify({ location: { latitude: 1, longitude: 2 } })));
  assert.deepEqual(await noAddress.json(), { latitude: 1, longitude: 2, address: null });
});

// Rate limits (v0.4 step 2).
test("over the limit, or the counter can't be checked: that answer, and Google is not called", async () => {
  for (const body of [{ input: "example", sessionToken: SESSION }, { mode: "resolve", placeId: "fake-place-1", sessionToken: SESSION }]) {
    for (const status of [429, 503] as const) {
      assert.equal((await handle(request(body), { ...env, quota: refuseAll(status) }, neverCalled)).status, status);
    }
    assert.equal((await handle(request(body), { ...env, quota: undefined }, neverCalled)).status, 503, "started without a quota: nothing is called");
  }
});

test("each call is charged just before it is made: a suggestion to Autocomplete, a pick to Place Details; a refused request spends nothing", async () => {
  const mine = allowAll();
  await handle(request({ input: "ab", sessionToken: SESSION }), { ...env, quota: mine }, neverCalled);
  await handle(request({ input: "example", sessionToken: "short" }), { ...env, quota: mine }, neverCalled);
  await handle(request({ input: "example", sessionToken: SESSION }, {}), { ...env, quota: mine }, neverCalled);
  await handle(request({ mode: "resolve", placeId: "../x", sessionToken: SESSION }), { ...env, quota: mine }, neverCalled);
  assert.equal(mine.asked.length, 0);
  const down = async () => new Response("", { status: 500 });
  await handle(request({ input: "example", sessionToken: SESSION }), { ...env, quota: mine }, down);
  await handle(request({ mode: "resolve", placeId: "fake-place-1", sessionToken: SESSION }), { ...env, quota: mine }, down);
  assert.deepEqual(mine.asked, [
    { fn: "place-suggest", charges: { daily: { "places.autocomplete": 1 } } },
    { fn: "place-suggest", charges: { daily: { "places.pick": 1, "places.getPlace": 1 }, leave: { "places.getPlace": PICKS_LEAVE } } },
  ]);
  assert.ok(DAILY_LIMITS["places.pick"] * 2 <= DAILY_LIMITS["places.getPlace"], "picks can take half of the Place Details ceiling at most");
});

test("the picks' own ceiling reached: refused, and the Place Details ceiling restaurants use is not spent (one check, all or nothing)", async () => {
  // The real quota, over a fake counter that refuses only the picks' ceiling.
  const sent: { p_shared: { bucket: string; limit: number }[] }[] = [];
  const db = async (_url: string, init: RequestInit) => {
    sent.push(JSON.parse(String(init.body)));
    return new Response(JSON.stringify({ ok: false, bucket: "places.pick:day" }));
  };
  const real = createQuota({ supabaseUrl: "http://db.test", secretKeys: "sb_secret_test", salt: "test-salt-0123456789abcdef" }, db);
  const res = await handle(request({ mode: "resolve", placeId: "fake-place-1", sessionToken: SESSION }), { ...env, quota: real }, neverCalled);
  assert.equal(res.status, 429);
  assert.equal((await res.json()).limit, "daily");
  assert.equal(sent.length, 1, "one database call names both ceilings, so the database counts both or neither");
  assert.deepEqual(sent[0].p_shared.map((c) => c.bucket).sort(), ["places.getPlace:day", "places.pick:day"]);
  // A pick is counted against a lower limit on the Place Details ceiling than
  // a restaurant card is, so the day's last calls are left for the cards.
  const details = sent[0].p_shared.find((c) => c.bucket === "places.getPlace:day")!;
  assert.equal(details.limit, DAILY_LIMITS["places.getPlace"] - PICKS_LEAVE);
  assert.ok(PICKS_LEAVE > 0 && details.limit > 0);
});
