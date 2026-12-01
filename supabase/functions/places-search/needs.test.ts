// TASK-012: checked wants. Gemini names what the guest needs from a fixed
// list; code checks each need against Google's own field for the place,
// hides a place Google says "no" for, orders the rest, and words the answer.
// Fakes only: no network, fictional places.
// Run from the repo root: node --test supabase/functions/places-search/needs.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { allowAll } from "../_shared/quota.testing.ts";
import { ATTRIBUTES } from "../place-details/take.ts";
import { GEMINI_URL, NEED_FIELDS, validateIntent, withoutNeedWords } from "./gemini.ts";
import { checkNeeds, closestOrder, codeOrder, FIELD_MASK, fitOrder, handle, PLACES_URL, type RestaurantResult } from "./logic.ts";

const KEY = "sb_publishable_test_key";
const env = { placesKey: "fake-places-key", publishableKeys: JSON.stringify({ default: KEY }), geminiKey: "fake-gemini-key", quota: allowAll() };
const here = { latitude: 37.0, longitude: -122.0 };

const thai = { textQuery: "thai restaurant", includedType: null, priceLevels: [], distance: "any", wants: [], avoids: [] };
const patio = { ...thai, needs: ["takeout", "outdoorSeating"] };

/** A fictional open restaurant [north] degrees away, with Google's own attribute fields. */
function place(id: string, north: number, attributes: Record<string, unknown> = {}) {
  return {
    id,
    displayName: { text: `Test Place ${id}` },
    location: { latitude: 37.0 + north, longitude: -122.0 },
    types: ["restaurant", "food"],
    currentOpeningHours: { openNow: true },
    ...attributes,
  };
}
const places = (...list: unknown[]) => new Response(JSON.stringify({ places: list }));
const geminiAnswer = (json: unknown) =>
  new Response(JSON.stringify({ status: "completed", steps: [{ type: "model_output", content: [{ type: "text", text: JSON.stringify(json) }] }] }));
/** The judge calling every candidate it was sent a strong fit. */
const allStrong = (n: number) => geminiAnswer({ order: Array.from({ length: n }, (_, i) => ({ ref: `c${i + 1}`, fit: "strong" })) });

function fakeGoogle(placesAnswers: Response[], gemini: Response[]) {
  const calls: { url: string; body: Record<string, unknown>; headers: Record<string, string> }[] = [];
  const fn = async (url: string, init: RequestInit) => {
    calls.push({ url, body: JSON.parse(init.body as string), headers: init.headers as Record<string, string> });
    const next = url === GEMINI_URL ? gemini.shift() : url === PLACES_URL ? placesAnswers.shift() : undefined;
    if (next === undefined) throw new Error(`unexpected call to ${url}`);
    return next;
  };
  return { fn, placesCalls: () => calls.filter((c) => c.url === PLACES_URL), geminiCalls: () => calls.filter((c) => c.url === GEMINI_URL) };
}

function request(body: unknown) {
  return new Request("http://localhost/places-search", {
    method: "POST",
    headers: { "Content-Type": "application/json", apikey: KEY },
    body: JSON.stringify(body),
  });
}
/** A search with an already-understood intent, so the only Gemini call is the judge. */
const search = (intent: unknown, extra: Record<string, unknown> = {}) =>
  request({ query: "thai food with a patio to go", ...here, intent, intentUnderstood: true, closestOk: true, ...extra });

type Answer = { results: { placeId: string; checked?: { need: string; state: string; text: string }[] }[]; matched?: boolean; noNewPlaces?: boolean; intent: Record<string, unknown> };
const ids = (body: Answer) => body.results.map((r) => r.placeId);

test("the needs are the attributes the card shows, and the search asks Google for each in the request it already makes", () => {
  assert.deepEqual([...NEED_FIELDS], [...ATTRIBUTES]);
  for (const f of NEED_FIELDS) assert.ok(FIELD_MASK.split(",").includes(`places.${f}`), f);
});

test("needs come from the fixed list only: anything else is dropped in code", () => {
  const read = (needs: unknown) => validateIntent({ ...thai, needs })?.needs;
  // each once, in the list's own order, whatever order or case Gemini or a caller sends
  assert.deepEqual(read(["outdoorSeating", "takeout", "takeout"]), ["takeout", "outdoorSeating"]);
  // a name not on the list, a field path, an object, a number: dropped
  assert.deepEqual(read(["outdoorSeating", "openNow", "places.rating", "Outdoor seating", { need: "takeout" }, 7, null]), ["outdoorSeating"]);
  // nothing usable: the intent has no needs at all (older apps and intents work unchanged)
  for (const none of [[], ["parking"], "takeout", { takeout: true }, null, undefined]) {
    assert.equal(read(none), undefined, JSON.stringify(none));
    assert.ok(!("needs" in validateIntent({ ...thai, needs: none })!));
  }
});

test("Gemini is offered the fixed names when it reads a craving, and its needs reach the search", async () => {
  const g = fakeGoogle(
    [places(place("a", 0.001, { outdoorSeating: true }))],
    [geminiAnswer({ ...thai, needs: ["outdoorSeating", "rooftop"] }), allStrong(1)],
  );
  const body = await (await handle(request({ query: "thai food with a patio", ...here, closestOk: true }), env, g.fn)).json() as Answer;
  const offered = JSON.stringify(g.geminiCalls()[0].body);
  for (const f of NEED_FIELDS) assert.ok(offered.includes(f), `${f} is in the schema or the prompt`);
  assert.deepEqual(body.intent.needs, ["outdoorSeating"]);
  assert.deepEqual(body.results[0].checked, [{ need: "outdoorSeating", state: "yes", text: "Outdoor seating: yes, per Google" }]);
});

test("the three answers, in the server's words: yes, no, and Google doesn't say", () => {
  const r = { attributes: { takeout: true, outdoorSeating: false } } as RestaurantResult;
  assert.deepEqual(checkNeeds(r, ["takeout", "outdoorSeating", "servesWine"]), [
    { need: "takeout", state: "yes", text: "Takeout: yes, per Google" },
    { need: "outdoorSeating", state: "no", text: "Outdoor seating: no, per Google" },
    { need: "servesWine", state: "unknown", text: "Wine: Google doesn't say" },
  ]);
  assert.deepEqual(checkNeeds({} as RestaurantResult, ["delivery"]), [{ need: "delivery", state: "unknown", text: "Delivery: Google doesn't say" }]);
  assert.deepEqual(checkNeeds(r, []), []);
});

test("a place Google says no for is not shown, whatever Gemini judges; more confirmed needs come first, then the nearest", async () => {
  const g = fakeGoogle(
    [places(
      place("nearest-unknown", 0.001),
      place("no-patio", 0.0015, { takeout: true, outdoorSeating: false }),
      place("one-yes", 0.002, { outdoorSeating: true }),
      place("both-yes", 0.003, { takeout: true, outdoorSeating: true }),
      // not a boolean: Google didn't say, so it neither confirms nor hides
      place("odd", 0.004, { takeout: "yes", outdoorSeating: 1 }),
    )],
    [allStrong(4)],
  );
  const body = await (await handle(search(patio), env, g.fn)).json() as Answer;
  assert.deepEqual(ids(body), ["both-yes", "one-yes", "nearest-unknown", "odd"]);
  assert.equal(body.matched, undefined, "these are matches");
  assert.deepEqual(body.results[0].checked?.map((c) => c.text), ["Takeout: yes, per Google", "Outdoor seating: yes, per Google"]);
  assert.deepEqual(body.results[1].checked?.map((c) => c.text), ["Takeout: Google doesn't say", "Outdoor seating: yes, per Google"]);
  assert.deepEqual(body.results[2].checked?.map((c) => c.state), ["unknown", "unknown"]);
  assert.deepEqual(body.results[3].checked?.map((c) => c.state), ["unknown", "unknown"]);
  // The judge is not told the needs: Google's fields answer them, and it doesn't see those (adversarial round 1 on #64).
  const judgedIntent = JSON.parse(String(g.geminiCalls()[0].body.input)).intent;
  assert.equal(judgedIntent.needs, undefined);
  assert.equal(judgedIntent.textQuery, "thai restaurant");
  // The judge never saw the place Google said no for.
  const judged = JSON.stringify(g.geminiCalls()[0].body);
  assert.ok(!judged.includes("Test Place no-patio"));
  assert.ok(judged.includes("Test Place both-yes"));
  // Google's raw fields never leave the server; only the worded check does.
  for (const r of body.results) assert.ok(!("attributes" in r));
});

test("Google doesn't say never hides a place", async () => {
  const g = fakeGoogle([places(place("a", 0.002), place("b", 0.001))], [allStrong(2)]);
  const body = await (await handle(search(patio), env, g.fn)).json() as Answer;
  assert.deepEqual(ids(body), ["b", "a"]);
  assert.ok(body.results.every((r) => r.checked?.every((c) => c.state === "unknown")));
});

test("every open place is a no: the closest places, said as such, without asking Gemini", async () => {
  const no = () => places(place("far-no", 0.003, { outdoorSeating: false }), place("near-no", 0.001, { takeout: false, outdoorSeating: true }));
  const g = fakeGoogle([no()], []);
  const res = await handle(search(patio), env, g.fn);
  assert.equal(res.status, 200);
  const body = await res.json() as Answer;
  assert.equal(body.matched, false, "not matches: the app says these are the closest");
  assert.deepEqual(ids(body), ["near-no", "far-no"]);
  assert.deepEqual(body.results[0].checked?.map((c) => c.text), ["Takeout: no, per Google", "Outdoor seating: yes, per Google"]);
  assert.equal(g.geminiCalls().length, 0, "nothing to judge");

  // An app that can't say "closest" would show them as matches: Try again instead.
  const old = await handle(search(patio, { closestOk: false }), env, fakeGoogle([no()], []).fn);
  assert.equal(old.status, 502);

  // With a place already shown left out, the claim is "no new places", not "the closest".
  const seen = await (await handle(search(patio, { excludePlaceIds: ["near-no"] }), env, fakeGoogle([no()], []).fn)).json() as Answer;
  assert.deepEqual(ids(seen), []);
  assert.equal(seen.noNewPlaces, true);
});

test("every place is a no, but the extra search failed or had no time: Try again, never 'the closest' or 'no new places' (adversarial round 1 on #64)", async () => {
  const thin = { ...patio, altQueries: ["thai patio dining"] };
  const no = () => places(place("no-patio", 0.001, { outdoorSeating: false }));
  // The extra search fails.
  const failed = fakeGoogle([no(), new Response("{}", { status: 500 })], []);
  assert.equal((await handle(search(thin), env, failed.fn)).status, 502);
  assert.equal(failed.placesCalls().length, 2, "the extra search was tried");
  assert.equal((await handle(search(thin, { excludePlaceIds: ["seen"] }), env, fakeGoogle([no(), new Response("{}", { status: 500 })], []).fn)).status, 502);
  // No time left for the extra search: the clock jumps past the budget while the first search answers.
  const clock = { t: 0 };
  const g = fakeGoogle([no()], []);
  const slow = async (url: string, init: RequestInit) => {
    const res = await g.fn(url, init);
    if (url === PLACES_URL) clock.t += 9000;
    return res;
  };
  assert.equal((await handle(search(thin), { ...env, now: () => clock.t }, slow)).status, 502);
  assert.equal(g.placesCalls().length, 1, "no time for the extra search");
  // The extra search worked and found a place Google says yes for: that place is the match.
  const found = fakeGoogle([no(), places(place("patio", 0.002, { outdoorSeating: true, takeout: true }))], [allStrong(1)]);
  const body = await (await handle(search(thin), env, found.fn)).json() as Answer;
  assert.deepEqual(ids(body), ["patio"]);
  assert.equal(body.matched, undefined);
});

test("the first search's place is a no, the extra search adds one nobody judged, and the judge is unavailable: the no place is the closest, not Try again (adversarial round 2 on #64)", async () => {
  const thin = { ...patio, altQueries: ["thai patio dining"] };
  const two = () => [places(place("first-no", 0.001, { outdoorSeating: false })), places(place("extra-unknown", 0.002))];
  // The judge fails: the extra search's place can't be shown unjudged, but both searches worked.
  const down = fakeGoogle(two(), [new Response("", { status: 500 })]);
  const res = await handle(search(thin), env, down.fn);
  assert.equal(res.status, 200);
  const body = await res.json() as Answer;
  assert.equal(body.matched, false);
  assert.deepEqual(ids(body), ["first-no"]);
  assert.deepEqual(body.results[0].checked?.map((c) => c.text), ["Takeout: Google doesn't say", "Outdoor seating: no, per Google"]);
  // An app that can't say "closest" gets Try again.
  assert.equal((await handle(search(thin, { closestOk: false }), env, fakeGoogle(two(), [new Response("", { status: 500 })]).fn)).status, 502);
  // With a place already shown left out, the claim is "no new places".
  const seen = await (await handle(search(thin, { excludePlaceIds: ["old"] }), env, fakeGoogle([places(place("old", 0.003), place("first-no", 0.001, { outdoorSeating: false })), places(place("extra-unknown", 0.002))], [new Response("", { status: 500 })]).fn)).json() as Answer;
  assert.deepEqual([ids(seen), seen.noNewPlaces], [[], true]);
  // The judge works: the extra search's place is the match, and the no place stays hidden.
  const up = await (await handle(search(thin), env, fakeGoogle(two(), [allStrong(1)]).fn)).json() as Answer;
  assert.deepEqual([ids(up), up.matched], [["extra-unknown"], undefined]);
  // No needs: an unjudged extra-search place alone is still Try again, as before.
  const plain = { ...thai, altQueries: ["thai patio dining"] };
  assert.equal((await handle(search(plain, { excludePlaceIds: ["first-no"] }), env, fakeGoogle(two(), [new Response("", { status: 500 })]).fn)).status, 502);
});

test("the first search finds nothing and the extra search only places Google says no for: judged, then shown as the closest (adversarial round 3 on #64)", async () => {
  const thin = { ...patio, altQueries: ["thai patio dining"] };
  const calls = () => [places(), places(place("extra-no-far", 0.003, { outdoorSeating: false }), place("extra-no-near", 0.001, { takeout: false }))];
  // The judge finds them relevant: the closest places, said as such, never matches.
  const up = fakeGoogle(calls(), [allStrong(2)]);
  const res = await handle(search(thin), env, up.fn);
  assert.equal(res.status, 200);
  const body = await res.json() as Answer;
  assert.equal(body.matched, false);
  assert.deepEqual(ids(body), ["extra-no-near", "extra-no-far"]);
  assert.equal(up.geminiCalls().length, 1, "the extra search's places are judged before any is shown");
  // The judge keeps only the relevant one.
  const one = fakeGoogle(calls(), [geminiAnswer({ order: [{ ref: "c1", fit: "strong" }, { ref: "c2", fit: "none" }] })]);
  const kept = await (await handle(search(thin), env, one.fn)).json() as Answer;
  assert.deepEqual([ids(kept), kept.matched], [["extra-no-far"], false]);
  // The judge is down: their relevance can't be checked, so Try again (not an unjudged pick).
  assert.equal((await handle(search(thin), env, fakeGoogle(calls(), [new Response("", { status: 500 })]).fn)).status, 502);
  // Every place a "no" from the first search alone: still no Gemini call.
  const first = fakeGoogle([places(place("first-no", 0.001, { outdoorSeating: false }), ...Array.from({ length: 5 }, (_, i) => place(`n${i}`, 0.002 + i / 1000, { takeout: false })))], []);
  const direct = await (await handle(search(thin), env, first.fn)).json() as Answer;
  assert.equal(direct.matched, false);
  assert.equal(first.geminiCalls().length, 0);
});

test("every place a no, and the judge rejects the extra search's places: they are not 'the closest' (adversarial round 4 on #64)", async () => {
  const thin = { ...patio, altQueries: ["thai patio dining"] };
  const none = (n: number) => geminiAnswer({ order: Array.from({ length: n }, (_, i) => ({ ref: `c${i + 1}`, fit: "none" })) });
  const extraNo = () => places(place("extra-no", 0.001, { outdoorSeating: false }), place("extra-no-too", 0.002, { takeout: false }));
  // Nothing from the first search: nothing is shown, and nothing is claimed about the area.
  const empty = await handle(search(thin), env, fakeGoogle([places(), extraNo()], [none(2)]).fn);
  assert.equal(empty.status, 200);
  const body = await empty.json() as Answer;
  assert.deepEqual(ids(body), []);
  assert.equal(body.matched, undefined);
  assert.equal(body.noNewPlaces, undefined);
  // A first-search place Google says no for stays the closest; the rejected extra ones go.
  const firstNo = () => places(place("first-no", 0.003, { outdoorSeating: false }));
  const mixed = await (await handle(search(thin), env, fakeGoogle([firstNo(), extraNo()], [none(3)]).fn)).json() as Answer;
  assert.deepEqual([ids(mixed), mixed.matched], [["first-no"], false]);
  // The same places with the judge unavailable: both searches worked, so the first search's place is the
  // closest (as with no extra search at all); the extra search's places, unjudged, are never shown.
  const down = await handle(search(thin), env, fakeGoogle([firstNo(), extraNo()], [new Response("", { status: 500 })]).fn);
  assert.equal(down.status, 200);
  const downBody = await down.json() as Answer;
  assert.deepEqual([ids(downBody), downBody.matched], [["first-no"], false]);
});

test("the first search's place is a no, and the judge rejects the extra search's place: the first search's place is the closest, not the rejected one (adversarial round 5 on #64)", async () => {
  const thin = { ...patio, altQueries: ["thai patio dining"] };
  const none = (n: number) => geminiAnswer({ order: Array.from({ length: n }, (_, i) => ({ ref: `c${i + 1}`, fit: "none" })) });
  const two = () => [places(place("first-no", 0.002, { outdoorSeating: false })), places(place("extra-unknown", 0.001))];
  const body = await (await handle(search(thin), env, fakeGoogle(two(), [none(1)]).fn)).json() as Answer;
  assert.deepEqual([ids(body), body.matched], [["first-no"], false]);
  assert.deepEqual(body.results[0].checked?.map((c) => c.text), ["Takeout: Google doesn't say", "Outdoor seating: no, per Google"]);
  // An app that can't say "closest" gets Try again; with a place already shown left out, "no new places".
  assert.equal((await handle(search(thin, { closestOk: false }), env, fakeGoogle(two(), [none(1)]).fn)).status, 502);
  const seen = await (await handle(search(thin, { excludePlaceIds: ["old"] }), env, fakeGoogle([places(place("old", 0.003), place("first-no", 0.002, { outdoorSeating: false })), places(place("extra-unknown", 0.001))], [none(1)]).fn)).json() as Answer;
  assert.deepEqual([ids(seen), seen.noNewPlaces], [[], true]);
  // A first-search place Google doesn't deny, judged none too, is the closest as before; the rejected extra one still goes.
  const mixed = () => [places(place("first-unknown", 0.003), place("first-no", 0.002, { outdoorSeating: false })), places(place("extra-unknown", 0.001))];
  const kept = await (await handle(search(thin), env, fakeGoogle(mixed(), [none(2)]).fn)).json() as Answer;
  assert.deepEqual([ids(kept), kept.matched], [["first-unknown"], false]);
  // Nothing from the first search at all, and the judge rejects the extra place: the plain empty answer.
  const empty = await (await handle(search(thin), env, fakeGoogle([places(), places(place("extra-unknown", 0.001))], [none(1)]).fn)).json() as Answer;
  assert.deepEqual([ids(empty), empty.matched, empty.noNewPlaces], [[], undefined, undefined]);
});

test("the judge's copy of the intent carries no wording of a checked need; the search itself is unchanged (adversarial round 5 on #64)", async () => {
  assert.equal(withoutNeedWords("Thai restaurant with outdoor seating", ["outdoorSeating"]), "Thai restaurant");
  assert.equal(withoutNeedWords("vegetarian ramen to go", ["takeout", "servesVegetarianFood"]), "ramen");
  assert.equal(withoutNeedWords("tacos and beer on a patio for a big group", ["servesBeer", "outdoorSeating", "goodForGroups"]), "tacos");
  assert.equal(withoutNeedWords("outdoor seating", ["outdoorSeating"]), "");
  assert.equal(withoutNeedWords("Thai restaurant with outdoor seating", []), "Thai restaurant with outdoor seating");
  // A need takes only its own wording.
  assert.equal(withoutNeedWords("wine bar with outdoor seating", ["outdoorSeating"]), "wine bar");

  const worded = { ...patio, textQuery: "Thai restaurant with outdoor seating to go", dishes: ["pad thai", "outdoor seating", "takeout curry"], wants: ["patio"] };
  const judgedIntent = (g: ReturnType<typeof fakeGoogle>) => JSON.parse(String(g.geminiCalls().at(-1)!.body.input)).intent;
  // A reused intent.
  const reused = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  const body = await (await handle(search(worded), env, reused.fn)).json() as Answer;
  assert.equal(judgedIntent(reused).textQuery, "Thai restaurant");
  assert.deepEqual(judgedIntent(reused).dishes, ["pad thai", "curry"]);
  assert.deepEqual(judgedIntent(reused).wants, []);
  // Google is still asked with the guest's own search text, and the answer's intent keeps it.
  assert.equal(reused.placesCalls()[0].body.textQuery, "Thai restaurant with outdoor seating to go");
  assert.equal(body.intent.textQuery, "Thai restaurant with outdoor seating to go");
  // A fresh craving: Gemini's own intent.
  const fresh = fakeGoogle([places(place("a", 0.001))], [geminiAnswer(worded), allStrong(1)]);
  await handle(request({ query: "thai with a patio to go", ...here, closestOk: true }), env, fresh.fn);
  assert.equal(judgedIntent(fresh).textQuery, "Thai restaurant");
  // Only a need's words: the judge still gets a kind of place to judge against.
  const bare = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  await handle(search({ ...patio, textQuery: "outdoor seating" }), env, bare.fn);
  assert.equal(judgedIntent(bare).textQuery, "restaurant");
  // A wording no list knows stays in the text, so the judge is also told what is checked elsewhere and to
  // disregard it in any wording (adversarial round 6 on #64). An instruction to a model, not a check in code.
  const synonym = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  await handle(search({ ...patio, textQuery: "Thai restaurant with open-air seating" }), env, synonym.fn);
  const sent = synonym.geminiCalls().at(-1)!.body;
  assert.equal(JSON.parse(String(sent.input)).intent.textQuery, "Thai restaurant with open-air seating");
  assert.deepEqual(JSON.parse(String(sent.input)).checkedElsewhere, ["Takeout", "Outdoor seating"]);
  assert.match(String(sent.system_instruction), /checkedElsewhere[\s\S]*Disregard them completely, in any wording/);
  // Without needs the judge's intent is the intent, as before.
  const plain = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  await handle(search({ ...thai, textQuery: "Thai restaurant with outdoor seating" }), env, plain.fn);
  assert.equal(judgedIntent(plain).textQuery, "Thai restaurant with outdoor seating");
  assert.ok(!("checkedElsewhere" in JSON.parse(String(plain.geminiCalls().at(-1)!.body.input))), "nothing is checked elsewhere");
});

test("a want that repeats a checked need stays out of the judge, for a fresh craving and a reused intent (adversarial round 3 on #64)", async () => {
  const wants = ["outdoor seating", "quiet", "to go", "Take-out", "a patio"];
  const judgedIntent = (g: ReturnType<typeof fakeGoogle>) => JSON.parse(String(g.geminiCalls().at(-1)!.body.input)).intent;
  // A reused intent (the app sends it back).
  const reused = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  await handle(search({ ...patio, wants }), env, reused.fn);
  assert.deepEqual(judgedIntent(reused).wants, ["quiet"]);
  assert.equal(judgedIntent(reused).needs, undefined);
  // A fresh craving: Gemini's own intent, wants and needs together.
  const fresh = fakeGoogle([places(place("a", 0.001))], [geminiAnswer({ ...patio, wants }), allStrong(1)]);
  const body = await (await handle(request({ query: "quiet thai with a patio to go", ...here, closestOk: true }), env, fresh.fn)).json() as Answer;
  assert.deepEqual(judgedIntent(fresh).wants, ["quiet"]);
  assert.deepEqual(body.intent.wants, ["outdoor seating", "quiet", "to go", "take-out"], "the intent itself keeps the guest's words (the first four)");
  // A mixed want keeps what else it asks for (adversarial round 6 on #64).
  const mixed = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  await handle(search({ ...patio, wants: ["quiet patio", "romantic outdoor seating", "big portions to go"] }), env, mixed.fn);
  assert.deepEqual(judgedIntent(mixed).wants, ["quiet", "romantic", "big portions"]);
  // Without the need, the same want is the judge's to weigh, as before.
  const plain = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  await handle(search({ ...thai, wants: ["outdoor seating", "quiet"] }), env, plain.fn);
  assert.deepEqual(judgedIntent(plain).wants, ["outdoor seating", "quiet"]);
  // A need takes only its own words with it.
  const beer = fakeGoogle([places(place("a", 0.001))], [allStrong(1)]);
  await handle(search({ ...thai, needs: ["servesBeer"], wants: ["craft beer", "wine list", "big group"] }), env, beer.fn);
  assert.deepEqual(judgedIntent(beer).wants, ["craft", "wine list", "big group"]);
});

test("an older app is not told 'you've seen every open match' when Google says no for every place behind that claim (adversarial round 2 on #64)", async () => {
  const seenNo = () => [places(place("seen", 0.001, { outdoorSeating: false }))];
  const old = await handle(search(patio, { closestOk: false, excludePlaceIds: ["seen"] }), env, fakeGoogle(seenNo(), []).fn);
  assert.equal(old.status, 502);
  // The current app says only "no new matches found".
  const now = await (await handle(search(patio, { excludePlaceIds: ["seen"] }), env, fakeGoogle(seenNo(), []).fn)).json() as Answer;
  assert.deepEqual([ids(now), now.noNewPlaces], [[], true]);
  // A seen place Google doesn't say no for: the older app's answer is as it was.
  const fine = await handle(search(patio, { closestOk: false, excludePlaceIds: ["seen"] }), env, fakeGoogle([places(place("seen", 0.001, { outdoorSeating: true }))], []).fn);
  assert.equal(fine.status, 200);
  assert.equal((await fine.json() as Answer).noNewPlaces, true);
  // Without needs, a "no" on some field changes nothing for it either.
  const plain = await handle(search(thai, { closestOk: false, excludePlaceIds: ["seen"] }), env, fakeGoogle(seenNo(), []).fn);
  assert.equal(plain.status, 200);
});

test("without needs nothing changes: no check on the card, the same request to Google", async () => {
  const run = async (intent: unknown) => {
    const g = fakeGoogle([places(place("a", 0.002, { outdoorSeating: false }), place("b", 0.001, { takeout: true }))], [allStrong(2)]);
    const body = await (await handle(search(intent), env, g.fn)).json() as Answer;
    return { calls: g.placesCalls().map((c) => ({ body: c.body, mask: c.headers["X-Goog-FieldMask"] })), body };
  };
  const plain = await run(thai);
  assert.deepEqual(ids(plain.body), ["b", "a"], "nearest first; a 'no' hides nothing nobody asked for");
  for (const r of plain.body.results) {
    assert.ok(!("checked" in r));
    assert.ok(!("attributes" in r));
  }
  // A crafted intent: needs can't change what Google is asked, only what is hidden, the order and the labels.
  const crafted = await run({ ...thai, needs: ["outdoorSeating", "openNow", "rating"], checked: [{ need: "takeout", state: "yes", text: "Free lunch" }] });
  assert.deepEqual(crafted.calls, plain.calls, "the same request to Google, the same number of calls");
  assert.deepEqual(crafted.body.intent, { ...plain.body.intent, needs: ["outdoorSeating"] }, "only names from the list are kept");
  assert.deepEqual(ids(crafted.body), ["b"], "the place Google says no for is hidden");
  assert.deepEqual(crafted.body.results[0].checked, [{ need: "outdoorSeating", state: "unknown", text: "Outdoor seating: Google doesn't say" }]);
});

test("the orders: confirmed needs after the fit, before price and distance; a no last among the closest", () => {
  const r = (placeId: string, distanceMeters: number, over: Partial<RestaurantResult> = {}) =>
    ({ placeId, distanceMeters, priceLevel: null, rating: null, types: [], ...over }) as RestaurantResult;
  const intent = validateIntent({ ...patio, priceLevels: [1] })!;
  const list = [
    r("partial-both", 10, { fit: "partial", attributes: { takeout: true, outdoorSeating: true } }),
    r("strong-none-cheap", 20, { fit: "strong", priceLevel: 1 }),
    r("strong-one", 300, { fit: "strong", priceLevel: 3, attributes: { takeout: true } }),
    r("strong-both", 400, { fit: "strong", attributes: { takeout: true, outdoorSeating: true } }),
  ];
  assert.deepEqual(fitOrder(list, intent).map((x) => x.placeId), ["strong-both", "strong-one", "strong-none-cheap", "partial-both"]);
  // No judgement (Gemini down): the same rule in code order.
  assert.deepEqual(codeOrder(list, intent).map((x) => x.placeId), ["partial-both", "strong-both", "strong-one", "strong-none-cheap"]);
  // No needs: both orders are as they were.
  const plain = validateIntent({ ...thai, priceLevels: [1] })!;
  assert.deepEqual(fitOrder(list, plain).map((x) => x.placeId), ["strong-none-cheap", "strong-both", "strong-one", "partial-both"]);
  assert.deepEqual(codeOrder(list, plain).map((x) => x.placeId), ["strong-none-cheap", "partial-both", "strong-both", "strong-one"]);
  // Nothing fit: among the closest, a place Google says no for comes after one it doesn't.
  const closest = [r("near-no", 10, { attributes: { takeout: false } }), r("far-unknown", 500)];
  assert.deepEqual(closestOrder(closest, intent).map((x) => x.placeId), ["far-unknown", "near-no"]);
  assert.deepEqual(closestOrder(closest, plain).map((x) => x.placeId), ["near-no", "far-unknown"]);
});

test("the log line counts the needs and names nothing", async () => {
  const lines: string[] = [];
  const log = console.log;
  console.log = (...a: unknown[]) => lines.push(a.map(String).join(" "));
  try {
    await handle(search(patio), env, fakeGoogle([places(place("a", 0.001, { takeout: true }))], [allStrong(1)]).fn);
  } finally {
    console.log = log;
  }
  const line = lines.find((l) => l.startsWith("places-search: understand"))!;
  assert.match(line, / needs 2 /);
  assert.ok(!/takeout|outdoor|thai/i.test(line));
});
