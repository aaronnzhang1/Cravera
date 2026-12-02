// Run from the repo root: node --test supabase/functions/places-search/logic.test.ts
// Fictional data only. The network is faked; nothing calls Google.
import { test } from "node:test";
import assert from "node:assert/strict";
import { allowAll, refuseAll } from "../_shared/quota.testing.ts";
import { MIN_DISPATCH_MS, UNDERSTAND_BUDGET_MS, understandTime } from "./logic.ts";
import {
  buildRequestBody,
  GRID_DEG,
  snapToGrid,
  zoneWall,
  DEFAULT_RADIUS_M,
  distanceMeters,
  handle,
  hoursOf,
  mapPlaces,
  MAX_RADIUS_M,
  parseInput,
  parsePublishableKeys,
  photoAuthor,
  photoAuthors,
  photoMapsUri,
} from "./logic.ts";
import { FIELD_MASK, shiftStartedToday } from "./logic.ts";

/** One of Google's current opening periods, with dates (fictional). */
function shift(openDate: string, openHour: number, closeDate: string, closeHour: number) {
  const point = (date: string, hour: number) => {
    const [year, month, day] = date.split("-").map(Number);
    return { date: { year, month, day }, hour, minute: 0 };
  };
  return { open: point(openDate, openHour), close: point(closeDate, closeHour) };
}

const KEY = "sb_publishable_test_key";
const quota = allowAll();
const env = { placesKey: "fake-places-key", publishableKeys: JSON.stringify({ default: KEY }), quota };
const here = { latitude: 37.0, longitude: -122.0 };
const input = { query: "ramen", ...here, radiusMeters: 5000 };

function place(overrides: Record<string, unknown> = {}) {
  return {
    id: "fake-place-1",
    displayName: { text: "Test Noodle House" },
    formattedAddress: "1 Example St, Testville",
    location: { latitude: 37.001, longitude: -122.001 },
    priceLevel: "PRICE_LEVEL_MODERATE",
    rating: 4.4,
    primaryTypeDisplayName: { text: "Ramen Restaurant" },
    types: ["ramen_restaurant", "restaurant", "food", "point_of_interest"],
    photos: [{
      name: "places/fake-place-1/photos/abc",
      authorAttributions: [{
        displayName: "Test Photographer",
        uri: "//maps.google.com/maps/contrib/fake",
        photoUri: "//lh3.googleusercontent.com/a/fake-avatar",
      }],
      googleMapsUri: "https://www.google.com/maps/place//data=fake-photo",
    }],
    currentOpeningHours: { openNow: true },
    ...overrides,
  };
}

function request(body: unknown, headers: Record<string, string> = { apikey: KEY }, method = "POST") {
  return new Request("http://localhost/places-search", {
    method,
    headers: { "Content-Type": "application/json", ...headers },
    body: method === "POST" ? JSON.stringify(body) : undefined,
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
  throw new Error("Places must not be called");
};

// --- access ---

test("rejects a request with no apikey and never calls Places", async () => {
  const res = await handle(request({ query: "ramen", ...here }, {}), env, neverCalled);
  assert.equal(res.status, 401);
});

test("rejects a wrong apikey", async () => {
  const res = await handle(request({ query: "ramen", ...here }, { apikey: "sb_publishable_other" }), env, neverCalled);
  assert.equal(res.status, 401);
});

test("fails closed when no publishable keys are configured", async () => {
  const res = await handle(request({ query: "ramen", ...here }), { ...env, publishableKeys: undefined }, neverCalled);
  assert.equal(res.status, 401);
});

test("rejects non-POST", async () => {
  const res = await handle(request(null, { apikey: KEY }, "GET"), env, neverCalled);
  assert.equal(res.status, 405);
});

test("returns 500 without calling Places when the Places key is missing", async () => {
  const res = await handle(request({ query: "ramen", ...here }), { ...env, placesKey: undefined }, neverCalled);
  assert.equal(res.status, 500);
});

test("parses publishable keys as object, array or plain string", () => {
  assert.deepEqual(parsePublishableKeys('{"default":"a","other":"b"}'), ["a", "b"]);
  assert.deepEqual(parsePublishableKeys('["a"]'), ["a"]);
  assert.deepEqual(parsePublishableKeys("a, b"), ["a", "b"]);
  assert.deepEqual(parsePublishableKeys(undefined), []);
});

// --- input ---

test("validates query and coordinates", () => {
  assert.equal(typeof parseInput({ query: "  ", ...here }), "string");
  assert.equal(typeof parseInput({ query: "x".repeat(201), ...here }), "string");
  assert.equal(typeof parseInput({ query: "ramen", latitude: 91, longitude: 0 }), "string");
  assert.equal(typeof parseInput({ query: "ramen", latitude: 89.9, longitude: 0 }), "string");
  assert.equal(typeof parseInput({ query: "ramen", latitude: -85.1, longitude: 0 }), "string");
  assert.equal(typeof parseInput({ query: "ramen", latitude: 85, longitude: 0 }), "object");
  assert.equal(typeof parseInput({ query: "ramen", latitude: "37", longitude: 0 }), "string");
  assert.equal(typeof parseInput(null), "string");
});

test("defaults and clamps the radius", () => {
  assert.equal((parseInput({ query: "ramen", ...here }) as { radiusMeters: number }).radiusMeters, DEFAULT_RADIUS_M);
  assert.equal(
    (parseInput({ query: "ramen", ...here, radiusMeters: 1e9 }) as { radiusMeters: number }).radiusMeters,
    MAX_RADIUS_M,
  );
  assert.equal(MAX_RADIUS_M, 50000, "Google's limit for a search area");
  assert.equal((parseInput({ query: "ramen", ...here, radiusMeters: 50000 }) as { radiusMeters: number }).radiusMeters, 50000);
  assert.equal((parseInput({ query: "ramen", ...here, radiusMeters: 50001 }) as { radiusMeters: number }).radiusMeters, 50000);
});

test("a bad body is a 400 and never calls Places", async () => {
  const res = await handle(request({ query: "", ...here }), env, neverCalled);
  assert.equal(res.status, 400);
});

// --- request to Places ---

test("always asks Places for open-now restaurants inside a box around the user", () => {
  const body = buildRequestBody(input);
  assert.equal(body.openNow, true);
  assert.equal(body.includedType, "restaurant");
  assert.equal(body.strictTypeFiltering, true);
  assert.equal(body.textQuery, "ramen");
  const { low, high } = body.locationRestriction.rectangle;
  assert.ok(low.latitude < 37 && high.latitude > 37);
  assert.ok(low.longitude < -122 && high.longitude > -122);
});

test("the box always contains the whole search circle", () => {
  // Codex's edge case: 20 km at 37°, a point 19,993 m due north.
  const edge = { query: "ramen", latitude: 37, longitude: -122, radiusMeters: 20000 };
  const { low, high } = buildRequestBody(edge).locationRestriction.rectangle;
  assert.ok(distanceMeters(37, -122, 37.1798, -122) < 20000);
  assert.ok(high.latitude > 37.1798);
  // Due east and west edges, at a high latitude where longitude degrees are short.
  const north = { query: "ramen", latitude: 69, longitude: 18, radiusMeters: 20000 };
  const box = buildRequestBody(north).locationRestriction.rectangle;
  for (let lng = 17; lng <= 19; lng += 0.001) {
    if (distanceMeters(69, 18, 69, lng) <= 20000) {
      assert.ok(lng >= box.low.longitude && lng <= box.high.longitude, `lng ${lng}`);
    }
  }
  assert.ok(low.latitude < 36.8202);
});

test("location privacy: Google gets only a snapped centre; two spots in one grid cell send the same box", () => {
  const a = buildRequestBody({ query: "ramen", latitude: 37.7712, longitude: -122.4131, radiusMeters: 800 });
  const b = buildRequestBody({ query: "ramen", latitude: 37.7748, longitude: -122.4149, radiusMeters: 800 });
  assert.deepEqual(a.locationRestriction, b.locationRestriction, "nothing tells the two spots apart");
  const { low, high } = a.locationRestriction.rectangle;
  const centre = { latitude: (low.latitude + high.latitude) / 2, longitude: (low.longitude + high.longitude) / 2 };
  assert.ok(Math.abs(centre.latitude - 37.77) < 1e-9 && Math.abs(centre.longitude - -122.41) < 1e-9, JSON.stringify(centre));
  assert.equal(GRID_DEG, 0.01);
  const snapped = snapToGrid(37.7712, -122.4131);
  assert.ok(snapped.padMeters > 700 && snapped.padMeters < 800, String(snapped.padMeters));
});

test("location privacy: the padded box still holds the whole exact circle, wherever the spot is in its cell", () => {
  for (const [lat, lng] of [[37.0049, -122.0049], [37.0051, -121.9951], [-33.8649, 151.2049], [69.0049, 18.0049], [0.0049, 0.0049]]) {
    for (const radiusMeters of [500, 805, 20000, MAX_RADIUS_M]) {
      const box = buildRequestBody({ query: "ramen", latitude: lat, longitude: lng, radiusMeters }).locationRestriction.rectangle;
      // The circle's edge points north, south, east and west.
      const dLat = (radiusMeters / 6_371_008.8) * (180 / Math.PI);
      const dLng = dLat / Math.cos((lat * Math.PI) / 180);
      for (const [pLat, pLng] of [[lat + dLat * 0.999, lng], [lat - dLat * 0.999, lng], [lat, lng + dLng * 0.999], [lat, lng - dLng * 0.999]]) {
        assert.ok(pLat >= box.low.latitude && pLat <= box.high.latitude, `${lat},${lng} r=${radiusMeters} lat ${pLat}`);
        assert.ok(pLng >= box.low.longitude && pLng <= box.high.longitude, `${lat},${lng} r=${radiusMeters} lng ${pLng}`);
      }
    }
  }
});

test("the box stays within Google's 180° width at every allowed latitude", () => {
  for (const latitude of [-85, -60, 0, 60, 85]) {
    const { low, high } = buildRequestBody({ query: "ramen", latitude, longitude: 0, radiusMeters: MAX_RADIUS_M }).locationRestriction.rectangle;
    assert.ok(high.longitude - low.longitude < 180, `lat ${latitude}`);
  }
});

test("a box across the antimeridian wraps instead of breaking", () => {
  const { low, high } = buildRequestBody({ query: "ramen", latitude: 0, longitude: 179.99, radiusMeters: MAX_RADIUS_M }).locationRestriction.rectangle;
  assert.ok(low.longitude > 179 && high.longitude < -179, `${low.longitude} .. ${high.longitude}`);
});

test("sends the Places key only in the header to Google", async () => {
  const { fn, calls } = fakeFetch(new Response(JSON.stringify({ places: [place()] })));
  const res = await handle(request({ query: "ramen", ...here }), env, fn);
  assert.equal(res.status, 200);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, "https://places.googleapis.com/v1/places:searchText");
  assert.equal((calls[0].init.headers as Record<string, string>)["X-Goog-Api-Key"], "fake-places-key");
  assert.equal(calls[0].init.redirect, "error");
  assert.ok(!(await res.clone().text()).includes("fake-places-key"));
});

// --- results ---

test("maps a Places result to card data", () => {
  const [r] = mapPlaces({ places: [place()] }, input);
  assert.equal(r.placeId, "fake-place-1");
  assert.equal(r.name, "Test Noodle House");
  assert.equal(r.cuisine, "Ramen Restaurant");
  assert.equal(r.priceLevel, 2);
  assert.equal(r.rating, 4.4);
  assert.equal(r.photoName, "places/fake-place-1/photos/abc");
  assert.equal(r.photoAuthor, "Test Photographer");
  assert.equal(r.photoAuthorUri, "https://maps.google.com/maps/contrib/fake");
  assert.deepEqual(r.photoAuthors, [{
    name: "Test Photographer",
    uri: "https://maps.google.com/maps/contrib/fake",
    avatarUri: "https://lh3.googleusercontent.com/a/fake-avatar",
  }]);
  assert.equal(r.photoMapsUri, "https://www.google.com/maps/place//data=fake-photo");
  assert.ok(r.distanceMeters > 100 && r.distanceMeters < 200);
});

test("drops closed places and places with unknown open status", () => {
  const results = mapPlaces({
    places: [
      place({ id: "closed", currentOpeningHours: { openNow: false } }),
      place({ id: "unknown", currentOpeningHours: undefined }),
      place({ id: "open" }),
    ],
  }, input);
  assert.deepEqual(results.map((r) => r.placeId), ["open"]);
});

test("drops open, in-radius places that are not restaurants", () => {
  const results = mapPlaces({
    places: [
      place({ id: "gas", types: ["gas_station", "point_of_interest"] }),
      place({ id: "no-types", types: undefined }),
      place({ id: "sushi", types: ["sushi_restaurant", "food"] }),
    ],
  }, input);
  assert.deepEqual(results.map((r) => r.placeId), ["sushi"]);
});

test("drops places outside the search circle (box corners)", () => {
  const corner = place({ id: "far", location: { latitude: 37.04, longitude: -122.05 } });
  assert.deepEqual(mapPlaces({ places: [corner] }, input), []);
});

test("photo author: missing name means no author; only https links", () => {
  assert.deepEqual(photoAuthor({}), { photoAuthor: null, photoAuthorUri: null });
  assert.deepEqual(photoAuthor({ authorAttributions: [{ displayName: " ", uri: "https://x.example" }] }), { photoAuthor: null, photoAuthorUri: null });
  assert.deepEqual(photoAuthor({ authorAttributions: [{ displayName: "A", uri: "javascript:alert(1)" }] }), { photoAuthor: "A", photoAuthorUri: null });
  assert.deepEqual(photoAuthor({ authorAttributions: [{ displayName: "A", uri: "http://x.example" }] }), { photoAuthor: "A", photoAuthorUri: null });
});

test("photo authors: every named author, none dropped; avatars only from Google's image host", () => {
  const authors = photoAuthors({
    authorAttributions: [
      { displayName: "A", uri: "https://x.example/a", photoUri: "https://lh3.googleusercontent.com/a" },
      { displayName: " ", uri: "https://x.example/skip" },
      { displayName: "B", photoUri: "https://evil.example/avatar.png" },
      { displayName: "C", photoUri: "https://googleusercontent.com.evil.example/c" },
      { displayName: "D" },
    ],
  });
  assert.deepEqual(authors, [
    { name: "A", uri: "https://x.example/a", avatarUri: "https://lh3.googleusercontent.com/a" },
    { name: "B", uri: null, avatarUri: null },
    { name: "C", uri: null, avatarUri: null },
    { name: "D", uri: null, avatarUri: null },
  ]);
  assert.deepEqual(photoAuthors({}), []);
  assert.deepEqual(photoAuthors({ authorAttributions: "nope" }), []);
});

test("photo Maps link: https Google links only", () => {
  assert.equal(photoMapsUri({ googleMapsUri: "https://maps.app.goo.gl/fake" }), "https://maps.app.goo.gl/fake");
  assert.equal(photoMapsUri({ googleMapsUri: "http://www.google.com/maps/fake" }), null);
  assert.equal(photoMapsUri({ googleMapsUri: "https://google.com.evil.example/maps" }), null);
  assert.equal(photoMapsUri({ googleMapsUri: "javascript:alert(1)" }), null);
  assert.equal(photoMapsUri({}), null);
});

test("missing optional fields become null, never demo data", () => {
  const [r] = mapPlaces({
    places: [place({ formattedAddress: undefined, priceLevel: undefined, rating: undefined, photos: undefined, primaryTypeDisplayName: undefined })],
  }, input);
  assert.equal(r.address, null);
  assert.equal(r.priceLevel, null);
  assert.equal(r.rating, null);
  assert.equal(r.photoName, null);
  assert.equal(r.cuisine, null);
});

test("no places is an empty list, not an error", async () => {
  const { fn } = fakeFetch(new Response("{}"));
  const res = await handle(request({ query: "ramen", ...here }), { ...env, now: () => 0 }, fn);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    results: [],
    intent: { textQuery: "ramen", includedType: null, priceLevels: [], distance: "any", wants: [], avoids: [] },
    serverTime: "1970-01-01T00:00:00.000Z",
  });
});

// --- failures ---

test("a Places error is a 502 that doesn't echo the upstream body", async () => {
  const { fn } = fakeFetch(new Response('{"error":"API key fake-places-key invalid"}', { status: 403 }));
  const res = await handle(request({ query: "ramen", ...here }), env, fn);
  assert.equal(res.status, 502);
  assert.ok(!(await res.text()).includes("fake-places-key"));
});

test("a network failure is a 502", async () => {
  const { fn } = fakeFetch(new Error("offline"));
  const res = await handle(request({ query: "ramen", ...here }), env, fn);
  assert.equal(res.status, 502);
});

test("Budget-friendly only inside a requested price range (ADR 0005)", async () => {
  const { reasonsFor } = await import("./logic.ts");
  const cheap = { priceLevel: 1, distanceMeters: 5000, rating: null } as unknown as Parameters<typeof reasonsFor>[0];
  assert.deepEqual(reasonsFor(cheap), []); // no range asked
  assert.deepEqual(reasonsFor(cheap, [3, 4]), []); // a relaxed retry found it outside the range
  assert.deepEqual(reasonsFor(cheap, [1, 2]), ["Budget-friendly"]);
});

// --- card hours (TASK-UI-5) ---

test("hours: Google's next closing time, offset and today's line, by the place's own day", () => {
  // 2026-06-01 is a Monday. 03:00 UTC is still Sunday 20:00 at UTC-7.
  const now = Date.parse("2026-06-01T03:00:00Z");
  const week = ["Monday: 9:00 AM – 9:00 PM", "Tuesday: x", "Wednesday: x", "Thursday: x", "Friday: x", "Saturday: x", "Sunday: 10:00 AM – 11:00 PM"];
  const periods = [shift("2026-05-31", 10, "2026-05-31", 23), shift("2026-06-01", 0, "2026-06-01", 21)];
  const p = { currentOpeningHours: { openNow: true, nextCloseTime: "2026-06-01T06:00:00Z", weekdayDescriptions: week, periods }, utcOffsetMinutes: -420 };
  assert.deepEqual(hoursOf(p, now), {
    closesAt: "2026-06-01T06:00:00.000Z", utcOffsetMinutes: -420, hoursToday: "10:00 AM – 11:00 PM", hoursDate: "2026-05-31",
    dayEndsAt: "2026-06-01T07:00:00.000Z", closesLocal: null,
  }, "no time zone: no closing clock time, the date from the offset");
  assert.equal(hoursOf({ ...p, utcOffsetMinutes: 0 }, now).hoursToday, "9:00 AM – 9:00 PM", "Monday at UTC");
});

test("hours: anything malformed, past, too far ahead or too long is left out", () => {
  const now = Date.parse("2026-06-01T03:00:00Z");
  const bad = [
    { currentOpeningHours: { nextCloseTime: "2026-05-31T00:00:00Z", weekdayDescriptions: ["a"] }, utcOffsetMinutes: 0 },
    { currentOpeningHours: { nextCloseTime: "2026-06-20T00:00:00Z", weekdayDescriptions: ["Monday: " + "x".repeat(61)] }, utcOffsetMinutes: 0 },
    { currentOpeningHours: { nextCloseTime: "soon", weekdayDescriptions: ["Monday: 9 – 5"] }, utcOffsetMinutes: 5000 },
    {},
  ];
  for (const p of bad) {
    const h = hoursOf(p, now);
    assert.equal(h.closesAt, null);
    assert.equal(h.hoursToday, null);
  }
  assert.equal(hoursOf(bad[2], now).utcOffsetMinutes, null);
});

test("a place whose own closing time has passed is left out, though Google said open", () => {
  const now = Date.now();
  const closed = place({ id: "closed", currentOpeningHours: { openNow: true, nextCloseTime: new Date(now - 1000).toISOString() } });
  const open = place({ id: "open", currentOpeningHours: { openNow: true, nextCloseTime: new Date(now + 60_000).toISOString() } });
  const unknown = place({ id: "unknown", currentOpeningHours: { openNow: true } });
  assert.deepEqual(mapPlaces({ places: [closed, open, unknown] }, input, now).map((r) => r.placeId), ["open", "unknown"]);
});

test("hours: the field mask asks for them, and they reach the card data", () => {
  for (const f of ["places.currentOpeningHours.nextCloseTime", "places.currentOpeningHours.weekdayDescriptions", "places.utcOffsetMinutes"]) {
    assert.ok(FIELD_MASK.split(",").includes(f), f);
  }
  const now = Date.now();
  const close = new Date(now + 3_600_000).toISOString();
  const [r] = mapPlaces({ places: [place({ currentOpeningHours: { openNow: true, nextCloseTime: close } })] }, input, now);
  assert.equal(r.closesAt, close);
});

test("hours: across the fall daylight-saving change, the closing time is the place's real clock", () => {
  // Sat 31 Oct 2026, 22:00 PDT (UTC-7) in Los Angeles; clocks fall back at 2 AM on Sunday.
  const now = Date.parse("2026-11-01T05:00:00Z");
  // Closes Sunday 3:00 AM PST (UTC-8) = 11:00 UTC. With the current -420 offset it would read 4 AM.
  const p = {
    currentOpeningHours: { openNow: true, nextCloseTime: "2026-11-01T11:00:00Z", weekdayDescriptions: ["Saturday: 5:00 PM – 3:00 AM"] },
    utcOffsetMinutes: -420,
    timeZone: { id: "America/Los_Angeles" },
  };
  const h = hoursOf(p, now);
  assert.equal(h.closesLocal, "2026-11-01T03:00");
  assert.equal(h.hoursDate, "2026-10-31", "Saturday at the place");
});

test("hours: the line is for the place's date at mapping time, sent with it", () => {
  const justBefore = Date.parse("2026-06-02T06:59:59Z"); // 23:59:59 Monday in Los Angeles (PDT)
  const periods = [shift("2026-06-01", 9, "2026-06-02", 2), shift("2026-06-02", 9, "2026-06-02", 22)];
  const p = { currentOpeningHours: { openNow: true, weekdayDescriptions: ["Monday: 9:00 AM – 2:00 AM", "Tuesday: 9:00 AM – 10:00 PM", "x", "x", "x", "x", "x"], periods }, timeZone: { id: "America/Los_Angeles" } };
  assert.deepEqual([hoursOf(p, justBefore).hoursToday, hoursOf(p, justBefore).hoursDate], ["9:00 AM – 2:00 AM", "2026-06-01"]);
  // Just after midnight it is Tuesday, but the place is open in Monday's shift:
  // "Today 9:00 AM – 10:00 PM" would leave out the hours it is open now, so no line.
  assert.deepEqual([hoursOf(p, justBefore + 2000).hoursToday, hoursOf(p, justBefore + 2000).hoursDate], [null, "2026-06-02"]);
});

test("hours: an unknown time zone gives no clock time rather than a guess", () => {
  assert.equal(zoneWall(Date.now(), "Not/AZone"), null);
});

test("hours: today's line is found by its weekday, whatever order Google uses", () => {
  const monday = Date.parse("2026-06-01T20:00:00Z"); // Monday 13:00 in Los Angeles
  const mondayFirst = ["Monday: 9:00 AM – 10:00 PM", "Tuesday: x", "Wednesday: x", "Thursday: x", "Friday: x", "Saturday: x", "Sunday: Closed"];
  const sundayFirst = ["Sunday: Closed", ...mondayFirst.slice(0, 6)];
  for (const week of [mondayFirst, sundayFirst]) {
    const p = { currentOpeningHours: { openNow: true, weekdayDescriptions: week, periods: [shift("2026-06-01", 9, "2026-06-01", 22)] }, timeZone: { id: "America/Los_Angeles" } };
    assert.equal(hoursOf(p, monday).hoursToday, "9:00 AM – 10:00 PM");
  }
  const other = { currentOpeningHours: { openNow: true, weekdayDescriptions: ["lunes: 9–22", "Monday: a", "Monday: b"] }, timeZone: { id: "America/Los_Angeles" } };
  assert.equal(hoursOf(other, monday).hoursToday, null, "no unique English line: nothing shown");
});

test("hours: the place's day ends by its own zone, even when clocks fall back at midnight", () => {
  // Santiago: on Sun 5 Apr 2026 at 00:00 (-03) clocks go back to Sat 23:00 (-04),
  // so Saturday ends at 04:00 UTC, not 03:00.
  const sat2230 = Date.parse("2026-04-05T01:30:00Z"); // Sat 22:30 -03
  const p = { currentOpeningHours: { openNow: true, weekdayDescriptions: ["Saturday: 12:00 PM – 1:00 AM"] }, timeZone: { id: "America/Santiago" } };
  const h = hoursOf(p, sat2230);
  assert.equal(h.hoursDate, "2026-04-04");
  assert.equal(h.dayEndsAt, "2026-04-05T04:00:00.000Z");
});

test("the answer carries the server's clock, so the app can correct a slow phone", async () => {
  const at = Date.parse("2026-06-01T20:00:00Z");
  const g = fakeFetch(new Response(JSON.stringify({ places: [place()] })));
  const res = await handle(request({ query: "ramen", ...here }), { ...env, now: () => at }, g.fn);
  assert.equal((await res.json()).serverTime, "2026-06-01T20:00:00.000Z");
});

test("hours: today's line only in a shift that began today; unknown periods hide it", () => {
  const periods = [shift("2026-06-01", 18, "2026-06-02", 2), shift("2026-06-02", 11, "2026-06-02", 22)];
  assert.equal(shiftStartedToday(periods, "2026-06-02T00:30"), false, "still in last night's shift");
  assert.equal(shiftStartedToday(periods, "2026-06-02T12:00"), true);
  assert.equal(shiftStartedToday(undefined, "2026-06-02T12:00"), false);
  assert.equal(shiftStartedToday([{ open: { day: 0, hour: 0, minute: 0 } }], "2026-06-02T12:00"), true, "open around the clock");
  assert.equal(shiftStartedToday([{ open: { hour: 9 }, close: { hour: 17 } }], "2026-06-02T12:00"), false, "no dates: unknown");
});

test("hours: a truncated opening (Google clipped the start of its week) is an unknown start: no today line", () => {
  const clipped = { ...shift("2026-06-02", 0, "2026-06-02", 2), open: { ...shift("2026-06-02", 0, "2026-06-02", 2).open, truncated: true } };
  const periods = [clipped, shift("2026-06-02", 18, "2026-06-02", 23)];
  assert.equal(shiftStartedToday(periods, "2026-06-02T00:30"), false);
  assert.equal(shiftStartedToday(periods, "2026-06-02T19:00"), true, "the evening shift really began today");
});

// Rate limits (v0.4 step 2).
const mustNotFetch = async () => {
  throw new Error("nothing upstream may be called");
};

test("over the limit, or the counter can't be checked: that answer, and neither Google nor Gemini is called", async () => {
  const withGemini = { ...env, geminiKey: "fake-gemini-key" };
  for (const body of [{ query: "ramen", ...here }, { query: "ramen", ...here, mode: "understand" }]) {
    for (const status of [429, 503] as const) {
      const res = await handle(request(body), { ...withGemini, quota: refuseAll(status) }, mustNotFetch);
      assert.equal(res.status, status);
    }
    const res = await handle(request(body), { ...withGemini, quota: undefined }, mustNotFetch);
    assert.equal(res.status, 503, "a function started without a quota calls nothing");
  }
});

test("each call is charged just before it is made; a request that calls nothing spends nothing", async () => {
  const mine = allowAll();
  const down = async () => new Response("", { status: 500 });
  const charged = async (body: Record<string, unknown>, gemini: boolean, fetchFn = down) => {
    mine.asked.length = 0;
    const res = await handle(request(body), { ...env, ...(gemini ? { geminiKey: "fake-gemini-key" } : {}), quota: mine }, fetchFn);
    assert.ok(mine.asked.every((a) => a.fn === "places-search"));
    return { status: res.status, charges: mine.asked.map((a) => a.charges) };
  };
  const search = { query: "ramen", ...here };
  const intent = { textQuery: "ramen", priceLevels: [], cuisines: ["ramen"] };
  const caller = (gemini: 0 | 1) => ({ daily: { gemini } });
  const textSearch = (calls: 1 | 2) => ({ clientCost: 0, daily: { "places.searchText": calls } });

  // Refused before any call: not a valid request, no key, or no time left at all.
  assert.deepEqual((await charged({ query: "", ...here }, true, mustNotFetch)).charges, []);
  mine.asked.length = 0;
  await handle(request(search, {}), { ...env, quota: mine }, mustNotFetch);
  assert.equal(mine.asked.length, 0);
  const expired = await charged({ ...search, budgetMs: 1000, intent, intentUnderstood: false }, true, mustNotFetch);
  assert.deepEqual(expired, { status: 502, charges: [] }, "a search with no time left calls nothing and spends nothing");
  assert.deepEqual((await charged({ ...search, budgetMs: 400, mode: "understand" }, true, mustNotFetch)).charges, []);

  // A search: the caller (with the Gemini call that reads the craving, when one is made), then both Places calls it may make.
  assert.deepEqual((await charged(search, false)).charges, [caller(0), textSearch(2)]);
  assert.deepEqual((await charged(search, true)).charges, [caller(1), textSearch(2)]);
  assert.deepEqual((await charged({ ...search, mode: "understand" }, true)).charges, [caller(1)], "understand-only never touches Text Search");
  assert.deepEqual((await charged({ ...search, intent, intentUnderstood: true }, true)).charges, [caller(0), textSearch(2)], "the app already read the craving");
  // Cheaper / Closer make one Places call at most, or none when the answer is known without one.
  assert.deepEqual((await charged({ ...search, intent, than: { distanceMeters: 500 } }, false)).charges, [caller(0), textSearch(1)]);
  assert.deepEqual((await charged({ ...search, intent, than: { priceLevel: 2 } }, false)).charges, [caller(0), textSearch(1)]);
  const free = await charged({ ...search, intent, than: { priceLevel: 0 } }, false, mustNotFetch);
  assert.deepEqual(free, { status: 200, charges: [caller(0)] }, "nothing is cheaper than free: no Places call, no Text Search charge");
  // A card 0 m away searches like any Closer (step 8: whether Google is called must not follow the exact distance).
  assert.deepEqual((await charged({ ...search, intent, than: { distanceMeters: 0 } }, false)).charges, [caller(0), textSearch(1)]);
});

test("the day's Text Search ceiling reached: 429 before Places is called, after the craving was read", async () => {
  const urls: string[] = [];
  const fetchFn = async (url: string) => {
    urls.push(url);
    if (url.includes("places.googleapis.com")) throw new Error("Places must not be called");
    return new Response("", { status: 500 });
  };
  const noTextSearch = {
    check: (_req: Request, _fn: string, charges: { daily: Record<string, number | undefined> }) =>
      Promise.resolve(charges.daily["places.searchText"] ? new Response(JSON.stringify({ limit: "daily" }), { status: 429 }) : null),
  };
  const res = await handle(request({ query: "ramen", ...here }), { ...env, geminiKey: "fake-gemini-key", quota: noTextSearch }, fetchFn);
  assert.equal(res.status, 429);
  assert.equal(urls.length, 1, "only the Gemini call that was paid for");
});

test("the request's time running out while the counter is asked: the Places call that was counted is still made", async () => {
  let clock = 0;
  let placesCalls = 0;
  // Asking for the Text Search ceiling takes the whole budget.
  const slowCounter = {
    check: (_req: Request, _fn: string, charges: { daily: Record<string, number | undefined> }) => {
      if (charges.daily["places.searchText"]) clock += 60_000;
      return Promise.resolve(null);
    },
  };
  const fetchFn = async (url: string) => {
    if (url.includes("places.googleapis.com")) placesCalls++;
    return new Response("", { status: 500 });
  };
  const res = await handle(request({ query: "ramen", ...here }), { ...env, now: () => clock, quota: slowCounter }, fetchFn);
  assert.equal(res.status, 502);
  assert.equal(placesCalls, 1, "counted, so called");
});

test("the understand step's time includes the time spent asking the counter", () => {
  assert.equal(understandTime(10_000, 0), UNDERSTAND_BUDGET_MS, "nothing spent: its whole budget");
  assert.equal(understandTime(10_000, 1200), UNDERSTAND_BUDGET_MS - 1200, "a slow counter comes off it, so the answer still reaches the app in time");
  assert.equal(understandTime(900, 100), 900, "never more than the request has left");
  assert.equal(understandTime(10_000, UNDERSTAND_BUDGET_MS + 500), MIN_DISPATCH_MS, "a call that was counted is still made");
});
