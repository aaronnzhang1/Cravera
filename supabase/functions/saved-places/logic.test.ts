// Run from the repo root: node --test supabase/functions/saved-places/logic.test.ts
// Fictional data only. The network is faked; nothing calls Google or Supabase.
import { test } from "node:test";
import assert from "node:assert/strict";
import { allowAll, refuseAll } from "../_shared/quota.testing.ts";
import { cityOf, FIELD_MASK, handle, HOURS_FIELD_MASK, hoursRequest, mapBasics, mapHours, MAX_BODY_BYTES, MAX_HOURS_PLACES } from "./logic.ts";

const KEY = "sb_publishable_test_key";
const TOKEN = "fake.user.token-0123456789abcdef";
const quota = allowAll();
const env = { supabaseUrl: "https://fake.supabase.test", placesKey: "fake-places-key", publishableKeys: JSON.stringify({ default: KEY }), quota };

function request(headers: Record<string, string> = { apikey: KEY, authorization: `Bearer ${TOKEN}` }, method = "POST", body: unknown = {}) {
  return new Request("http://localhost/saved-places", {
    method,
    headers: { "Content-Type": "application/json", ...headers },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
}
const neverCalled = async () => {
  throw new Error("must not be called");
};
const place = (id: string) => ({
  id,
  displayName: { text: `Test Place ${id}` },
  formattedAddress: "1 Fictional St, Testville",
  location: { latitude: 10, longitude: 20 },
  addressComponents: [{ longText: "Testville", types: ["locality", "political"] }],
});

/** Supabase answers the caller's rows; Google answers per place. */
function backend(rows: unknown, opts: { rowsStatus?: number; slow?: string[] } = {}) {
  const calls: { url: string; init: RequestInit }[] = [];
  const fn = async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    if (url.includes("/rest/v1/saved_places")) return new Response(JSON.stringify(rows), { status: opts.rowsStatus ?? 200 });
    const id = url.split("/").pop()!;
    if (id === "gone") return new Response("", { status: 404 });
    if (id === "down") return new Response("", { status: 500 });
    if (opts.slow?.includes(id)) {
      await new Promise((_, reject) => init.signal?.addEventListener("abort", () => reject(new DOMException("aborted", "AbortError"))));
    }
    return new Response(JSON.stringify(place(id)));
  };
  return { fn, calls };
}

test("needs POST, the publishable key and a signed-in caller, before any call", async () => {
  assert.equal((await handle(request(undefined, "GET"), env, neverCalled)).status, 405);
  assert.equal((await handle(request({ authorization: `Bearer ${TOKEN}` }), env, neverCalled)).status, 401);
  assert.equal((await handle(request({ apikey: KEY }), env, neverCalled)).status, 401, "no access token");
  assert.equal((await handle(request(), { ...env, placesKey: undefined }, neverCalled)).status, 500);
});

test("reads only the caller's own rows with their token; IDs in the body are ignored", async () => {
  const b = backend([{ place_id: "a" }, { place_id: "gone" }, { place_id: "down" }, { place_id: "a" }, { place_id: "x/../y" }]);
  const res = await handle(request(undefined, "POST", { placeIds: ["someone-elses"] }), env, b.fn);
  assert.equal(res.status, 200);
  const rowsCall = b.calls[0];
  assert.ok(rowsCall.url.startsWith("https://fake.supabase.test/rest/v1/saved_places?"));
  assert.equal((rowsCall.init.headers as Record<string, string>).Authorization, `Bearer ${TOKEN}`);
  const google = b.calls.slice(1);
  assert.deepEqual(google.map((c) => c.url.split("/").pop()), ["a", "gone", "down"], "own, unique, well-formed IDs only");
  assert.ok(!google.some((c) => c.url.includes("someone-elses")));
  for (const c of google) {
    const h = c.init.headers as Record<string, string>;
    assert.equal(h["X-Goog-FieldMask"], FIELD_MASK);
    assert.ok(!c.url.includes("fake-places-key"));
  }
  const { places } = await res.json();
  assert.deepEqual(places[0], { placeId: "a", name: "Test Place a", address: "1 Fictional St, Testville", city: "Testville", latitude: 10, longitude: 20, cuisine: null, photo: null });
  assert.deepEqual(places[1], { placeId: "gone", error: "not_found" });
  assert.deepEqual(places[2], { placeId: "down", error: "unavailable" });
});

test("an expired token is refused without any Google call", async () => {
  const b = backend({}, { rowsStatus: 401 });
  assert.equal((await handle(request(), env, b.fn)).status, 401);
  assert.equal(b.calls.length, 1);
});

test("no saved places: no Google calls", async () => {
  const b = backend([]);
  const { places } = await (await handle(request(), env, b.fn)).json();
  assert.deepEqual(places, []);
  assert.equal(b.calls.length, 1);
});

test("a deadline returns the finished places; stalled ones come back unavailable", async () => {
  const b = backend([{ place_id: "fast" }, { place_id: "stuck" }], { slow: ["stuck"] });
  const started = Date.now();
  const { places } = await (await handle(request(), env, b.fn, 200)).json();
  assert.ok(Date.now() - started < 2000);
  assert.equal(places[0].name, "Test Place fast");
  assert.deepEqual(places[1], { placeId: "stuck", error: "unavailable" });
});

test("the field mask stays in the Pro tier: photo references and the type's name, no ratings, reviews, hours or price", () => {
  const fields = FIELD_MASK.split(",");
  for (const f of ["photos", "primaryTypeDisplayName"]) assert.ok(fields.includes(f), f);
  // Each of these is Enterprise (or above) and would raise the price of every lookup.
  for (const f of ["rating", "userRatingCount", "reviews", "regularOpeningHours", "currentOpeningHours", "priceLevel", "websiteUri"]) {
    assert.ok(!fields.includes(f), f);
  }
});

test("mapping: the type's display name and the first photo that credits its authors", () => {
  const photo = (name: string, authors: unknown[]) => ({ name, authorAttributions: authors, googleMapsUri: "https://maps.google.com/fake" });
  const m = mapBasics({
    displayName: { text: "Test Noodle House" },
    primaryTypeDisplayName: { text: "Ramen Restaurant" },
    photos: [
      photo("not a photo name", [{ displayName: "Test Author" }]),
      photo("places/p1/photos/no-author", []),
      photo("places/p1/photos/ok", [{ displayName: "Test Author", uri: "https://maps.google.com/contrib/1" }]),
      photo("places/p1/photos/second", [{ displayName: "Second Author" }]),
    ],
  }, "p1") as { cuisine: unknown; photo: { name: string; authors: { name: string }[] } | null };
  assert.equal(m.cuisine, "Ramen Restaurant");
  assert.equal(m.photo?.name, "places/p1/photos/ok");
  assert.deepEqual(m.photo?.authors.map((a) => a.name), ["Test Author"]);

  const none = mapBasics({ displayName: { text: "N" }, primaryTypeDisplayName: { text: 5 }, photos: "x" }, "p1") as { cuisine: unknown; photo: unknown };
  assert.deepEqual([none.cuisine, none.photo], [null, null]);
});

test("mapping: no name is unavailable; bad coordinates are dropped together", () => {
  assert.deepEqual(mapBasics({}, "x"), { placeId: "x", error: "unavailable" });
  const m = mapBasics({ displayName: { text: "N" }, location: { latitude: 200, longitude: 1 } }, "x") as { latitude: unknown; longitude: unknown };
  assert.equal(m.latitude, null);
  assert.equal(m.longitude, null);
});

test("city: locality, else postal town, else county", () => {
  assert.equal(cityOf([{ longText: "Testshire", types: ["administrative_area_level_2"] }, { longText: "Testford", types: ["postal_town"] }]), "Testford");
  assert.equal(cityOf([{ longText: "Testshire", types: ["administrative_area_level_2"] }]), "Testshire");
  assert.equal(cityOf(null), null);
});

test("the deadline covers the database read too: a slow read leaves less time for Google", async () => {
  const calls: string[] = [];
  const fn = async (url: string, init: RequestInit) => {
    calls.push(url);
    if (url.includes("/rest/v1/")) {
      await new Promise((r) => setTimeout(r, 150));
      return new Response(JSON.stringify([{ place_id: "stuck" }]));
    }
    await new Promise((_, reject) => init.signal?.addEventListener("abort", () => reject(new DOMException("aborted", "AbortError"))));
    return new Response("{}");
  };
  const started = Date.now();
  const { places } = await (await handle(request(), env, fn, 250)).json();
  const took = Date.now() - started;
  assert.ok(took < 600, `answered in ${took} ms`);
  assert.deepEqual(places, [{ placeId: "stuck", error: "unavailable" }]);
});

test("logs never carry a place ID, the caller's token or the Places key", async () => {
  const lines: string[] = [];
  const original = { log: console.log, error: console.error, warn: console.warn, info: console.info };
  for (const k of ["log", "error", "warn", "info"] as const) console[k] = (...args: unknown[]) => void lines.push(args.map(String).join(" "));
  try {
    // Every failure path that logs: Google errors, a thrown request, a failed rows read.
    const b = backend([{ place_id: "secretplace1" }, { place_id: "down" }]);
    await handle(request(), env, b.fn);
    await handle(request(), env, async (url: string, init: RequestInit) => {
      if (url.includes("/rest/v1/")) return b.fn(url, init);
      throw new TypeError("network down for secretplace1");
    });
    await handle(request(), env, backend({}, { rowsStatus: 500 }).fn);
    await handle(request(), env, async () => {
      throw new TypeError("rows down");
    });
  } finally {
    Object.assign(console, original);
  }
  assert.ok(lines.length > 0, "the failure paths did log");
  for (const line of lines) {
    for (const secret of ["secretplace1", "down", TOKEN, "fake-places-key"]) {
      assert.ok(!line.includes(secret), `log line carries ${secret}: ${line}`);
    }
  }
});

// Rate limits (v0.4 step 2).
const savedList = (n: number, google: (url: string) => Promise<Response> | Response) => {
  const lookups: string[] = [];
  const fn = async (url: string) => {
    if (url.includes("/rest/v1/saved_places")) return new Response(JSON.stringify(Array.from({ length: n }, (_, i) => ({ place_id: `fake-${i}` }))));
    lookups.push(url);
    return google(url);
  };
  return { fn, lookups };
};
const found = (url: string) => new Response(JSON.stringify({ id: url.split("/").pop(), displayName: { text: "Test Place" } }));

test("over the limit, or the counter can't be checked, before any lookup: that answer, and Google is not called", async () => {
  for (const [quotaForTest, status] of [[refuseAll(429), 429], [refuseAll(503), 503], [undefined, 503]] as const) {
    const list = savedList(2, () => {
      throw new Error("Google must not be called");
    });
    const res = await handle(request(), { ...env, quota: quotaForTest }, list.fn);
    assert.equal(res.status, status);
    assert.equal(list.lookups.length, 0);
  }
});

test("each lookup is charged on its own, to the caller and to the day, just before it is made; an empty list costs nothing", async () => {
  const mine = allowAll();
  await handle(request(), { ...env, quota: mine }, savedList(0, found).fn);
  assert.equal(mine.asked.length, 0);
  const list = savedList(3, found);
  const res = await handle(request(), { ...env, quota: mine }, list.fn);
  assert.equal(res.status, 200);
  assert.equal(list.lookups.length, 3);
  assert.deepEqual(mine.asked, Array(3).fill({ fn: "saved-places", charges: { daily: { "places.getPlace": 1 } } }));
});

test("lookups the deadline never lets start are never charged", async () => {
  const mine = allowAll();
  // Every lookup stalls: only the first batch of workers ever starts one.
  const list = savedList(20, () => new Promise<Response>(() => {}));
  const res = await handle(request(), { ...env, quota: mine }, list.fn, 150);
  assert.equal(res.status, 200);
  assert.ok(list.lookups.length > 0 && list.lookups.length < 20, "the test needs a list longer than one batch");
  assert.equal(mine.asked.length, list.lookups.length, "one charge per lookup started, none for the queue");
  assert.ok((await res.json()).places.every((p: { error?: string }) => p.error === "unavailable"));
});

test("the limit reached part of the way through a list: no more lookups, what was looked up is returned", async () => {
  let allowed = 2;
  const twoThenNo = {
    check: () => Promise.resolve(allowed-- > 0 ? null : new Response("{}", { status: 429 })),
  };
  const list = savedList(8, found);
  const res = await handle(request(), { ...env, quota: twoThenNo }, list.fn);
  assert.equal(res.status, 200);
  assert.equal(list.lookups.length, 2, "only the lookups that were paid for");
  const places = (await res.json()).places as { name?: string; error?: string }[];
  assert.equal(places.filter((p) => p.name === "Test Place").length, 2);
  assert.equal(places.filter((p) => p.error === "unavailable").length, 6);
});

test("reading the saved list used up the deadline: nothing is counted and Google is not called", async () => {
  const mine = allowAll();
  let lookups = 0;
  const fn = async (url: string) => {
    if (url.includes("/rest/v1/saved_places")) {
      await new Promise((resolve) => setTimeout(resolve, 80));
      return new Response(JSON.stringify(Array.from({ length: 8 }, (_, i) => ({ place_id: `fake-${i}` }))));
    }
    lookups++;
    return found(url);
  };
  const res = await handle(request(), { ...env, quota: mine }, fn, 30);
  assert.equal(res.status, 200);
  assert.equal(mine.asked.length, 0);
  assert.equal(lookups, 0);
  assert.ok((await res.json()).places.every((p: { error?: string }) => p.error === "unavailable"));
});

// TASK-011 PR 3: "Open now from your list".

test("hours: only the caller's own saved places, 1 to 3 distinct valid IDs, else nothing is looked up", async () => {
  const rows = [{ place_id: "a" }, { place_id: "b" }, { place_id: "c" }, { place_id: "d" }];
  for (const [hours, status, why] of [
    [["a", "someone-elses"], 403, "an ID that is not one of the caller's saved places"],
    [["not saved"], 400, "a malformed ID"],
    [["a", "b", "c", "d"], 400, "more than 3"],
    [["a", "a"], 400, "duplicates"],
    [[], 400, "none"],
    ["a", 400, "not a list"],
  ] as const) {
    const b = backend(rows);
    const res = await handle(request(undefined, "POST", { hours }), env, b.fn);
    assert.equal(res.status, status, why);
    assert.ok(!b.calls.some((c) => c.url.startsWith("https://places.googleapis.com")), `${why}: Google is not called`);
  }
  assert.equal(MAX_HOURS_PLACES, 3);
});

test("hours: the caller's rows are read with their token; each place is looked up once with the hours mask and counted", async () => {
  const b = backend([{ place_id: "a" }, { place_id: "b" }, { place_id: "c" }]);
  const mine = allowAll();
  const res = await handle(request(undefined, "POST", { hours: ["c", "a"] }), { ...env, quota: mine }, b.fn);
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.deepEqual(body.hours.map((h: { placeId: string }) => h.placeId), ["c", "a"]);
  assert.ok(Math.abs(Date.parse(body.serverTime) - Date.now()) < 5000, "the server's clock comes with the hours");
  assert.equal((b.calls[0].init.headers as Record<string, string>).Authorization, `Bearer ${TOKEN}`);
  const google = b.calls.slice(1);
  assert.deepEqual(google.map((c) => c.url.split("/").pop()), ["c", "a"]);
  for (const c of google) assert.equal((c.init.headers as Record<string, string>)["X-Goog-FieldMask"], HOURS_FIELD_MASK);
  assert.deepEqual(mine.asked, Array(2).fill({ fn: "saved-places", charges: { daily: { "places.getPlace": 1 } } }));
});

test("hours: refused by the limits before anything is looked up", async () => {
  const b = backend([{ place_id: "a" }]);
  const res = await handle(request(undefined, "POST", { hours: ["a"] }), { ...env, quota: refuseAll(429) }, b.fn);
  assert.equal(res.status, 429);
  assert.ok(!b.calls.some((c) => c.url.startsWith("https://places.googleapis.com")));
});

test("hours: Google's open-now word, price level and closing time", () => {
  const now = Date.parse("2026-12-01T20:00:00Z");
  const h = mapHours({
    currentOpeningHours: { openNow: true, nextCloseTime: "2026-12-02T06:00:00Z" },
    utcOffsetMinutes: -480,
    timeZone: { id: "America/Los_Angeles" },
    priceLevel: "PRICE_LEVEL_MODERATE",
  }, "a", now) as Record<string, unknown>;
  assert.equal(h.openNow, true);
  assert.equal(h.priceLevel, "$$");
  assert.equal(h.closesAt, "2026-12-02T06:00:00.000Z");
  assert.equal(h.closesLocal, "2026-12-01T22:00");
  // Google said open, but the answer is read at or after its closing time.
  for (const at of [Date.parse("2026-12-02T06:00:00Z"), Date.parse("2026-12-02T06:00:01Z")]) {
    const crossed = mapHours({ currentOpeningHours: { openNow: true, nextCloseTime: "2026-12-02T06:00:00Z" } }, "a", at) as Record<string, unknown>;
    assert.equal(crossed.openNow, false, "closed once its closing time has come");
  }
  const none = mapHours({}, "a", now) as Record<string, unknown>;
  assert.deepEqual([none.openNow, none.priceLevel, none.closesAt], [null, null, null]);
  assert.equal(hoursRequest({ hours: ["a", "b"] })?.length, 2);
});

test("the list request is unchanged: an empty body still lists, without the hours mask", async () => {
  const b = backend([{ place_id: "a" }]);
  const res = await handle(new Request("http://localhost/saved-places", { method: "POST", headers: { apikey: KEY, authorization: `Bearer ${TOKEN}` } }), env, b.fn);
  assert.equal(res.status, 200);
  assert.equal((await res.json()).places[0].placeId, "a");
  assert.equal((b.calls[1].init.headers as Record<string, string>)["X-Goog-FieldMask"], FIELD_MASK);
});

test("a large or slow body is cut off by size or time, before the database or Google is called", async () => {
  const headers = { apikey: KEY, authorization: `Bearer ${TOKEN}` };
  // Larger than the cap, streamed without a length.
  let cancelled = false;
  const big = new ReadableStream<Uint8Array>({
    pull(c) {
      c.enqueue(new Uint8Array(1000).fill(32));
    },
    cancel() {
      cancelled = true;
    },
  });
  const tooLarge = await handle(new Request("http://localhost/saved-places", { method: "POST", headers, body: big, duplex: "half" } as RequestInit), env, neverCalled);
  assert.equal(tooLarge.status, 413);
  assert.ok(cancelled, "the upload is stopped");
  assert.ok(MAX_BODY_BYTES <= 2000);

  // A body that never finishes: stopped at the deadline.
  const slow = new ReadableStream<Uint8Array>({ pull: () => new Promise(() => {}) });
  const started = Date.now();
  const timedOut = await handle(new Request("http://localhost/saved-places", { method: "POST", headers, body: slow, duplex: "half" } as RequestInit), env, neverCalled, 50);
  assert.equal(timedOut.status, 408);
  assert.ok(Date.now() - started < 2000);
});
