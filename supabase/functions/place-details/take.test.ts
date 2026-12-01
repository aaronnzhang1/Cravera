// Run from the repo root: node --test supabase/functions/place-details/take.test.ts
// Fictional data only. Gemini is faked; nothing calls Google.
import { test } from "node:test";
import assert from "node:assert/strict";
import { allowAll } from "../_shared/quota.testing.ts";
import { checkFacts, checkTake, explain, orderReviews, parseTakeInput, templateTake } from "./take.ts";
import { handle, type Details } from "./logic.ts";

const details = (over: Partial<Details> = {}): Details => ({
  placeId: "fake-1",
  photos: [],
  reviews: [
    { authorName: "A", authorUri: null, authorPhotoUri: null, rating: 5, relativeTime: null, text: "Great broth", mapsUri: null },
    { authorName: "B", authorUri: null, authorPhotoUri: null, rating: 2, relativeTime: null, text: "Too salty", mapsUri: null },
  ],
  editorialSummary: "A fictional ramen spot.",
  reviewSummary: null,
  websiteUri: null,
  mapsUri: null,
  attributes: { takeout: false, delivery: true, dineIn: true },
  rating: 4.4,
  priceLevel: 2,
  typeName: "Ramen Restaurant",
  ...over,
});
const noRange = { craving: "cozy ramen", priceLevels: [] };
const cheap = { craving: "cheap ramen", priceLevels: [1, 2] };

test("facts: only supported references, worded by us, at most 3", () => {
  const d = details();
  assert.deepEqual(checkFacts(["dineIn", "rating"], d, noRange).map((f) => f.text), ["Dine-in", "Rated 4.4 on Google"]);
  // takeout false while delivery is true: no takeout item
  assert.deepEqual(checkFacts(["takeout"], d, noRange), []);
  // absent attribute, unknown field, review number, free text: all dropped
  assert.deepEqual(checkFacts(["outdoorSeating", "menu", 1, "Great broth", { field: "dineIn" }], d, noRange), []);
  // duplicates and the cap
  assert.equal(checkFacts(["dineIn", "dineIn", "delivery", "rating", "priceLevel"], d, cheap).length, 3);
  assert.equal(checkFacts("dineIn", d, noRange).length, 0);
});

test("facts: a price is a reason only inside a requested range", () => {
  const d = details();
  assert.deepEqual(checkFacts(["priceLevel"], d, noRange), []); // no range asked
  assert.deepEqual(checkFacts(["priceLevel"], d, { craving: null, priceLevels: [1] }), []); // outside
  assert.deepEqual(checkFacts(["priceLevel"], d, cheap).map((f) => f.text), ["Moderate ($$)"]);
  assert.deepEqual(checkFacts(["rating"], details({ rating: null }), noRange), []);
});

test("take: a clean note passes", () => {
  assert.equal(checkTake("  Cozy spot with rich broth.  You can eat in, which suits a slow dinner. "), "Cozy spot with rich broth. You can eat in, which suits a slow dinner.");
});

test("take: anything we can't check is dropped", () => {
  for (const bad of [
    "Rated 4.4 by guests.", // digit
    "Dinner is 20 for two.", // number copied from a craving
    "Dinner is twenty for two.", // number word
    "Ramen for under twenty.",
    "Great value at $$.", // currency sign
    "Mains are about fifteen dollars.", // price word
    "A cheap price for great ramen.",
    "A budget-friendly spot with inexpensive ramen.", // qualitative price
    "Affordable and filling.",
    "Great value for the area.",
    "A fancy night out.",
    "Open late, so no rush.", // hours
    "It closes soon, go now.",
    "A great late night taco spot.", // availability, indirectly
    "The kitchen is still serving.",
    "Tables are available at the moment.",
    "Currently a quiet spot.",
    "They serve tacos late into the night.",
    "Perfect for a weekend brunch.",
    "Grab a bite any time.",
    "See https://example.com for the menu.", // link
    "Menu at example.com.",
    "A. B. C. D.", // too many sentences
    "x".repeat(281), // too long
    "",
    42,
    null,
  ]) {
    assert.equal(checkTake(bad), null, String(bad));
  }
});

test("template take: checked fields only, no numbers, prices or hours, and no claim of a fit", () => {
  const t = templateTake(details(), noRange);
  assert.equal(t, "Here's a ramen restaurant where you can eat in. Have a look at what Google and its reviewers say below.");
  assert.equal(checkTake(t), t);
  assert.ok(!/fit|craving/i.test(t));
  // the craving never reaches the template (it could carry a number)
  assert.ok(!/\d/.test(templateTake(details(), { craving: "ramen under 20", priceLevels: [] })));
  // nothing known: still safe
  assert.equal(templateTake(details({ typeName: null, attributes: {} }), { craving: null, priceLevels: [] }), "Here's a place. Have a look at what Google and its reviewers say below.");
  // a type name that breaks the rules is left out
  assert.equal(templateTake(details({ typeName: "Open 24 Hours Diner", attributes: {} }), noRange), "Here's what Google and its reviewers say about this place.");
});

test("review order: only numbers we sent; the rest keep Google's order", () => {
  assert.deepEqual(orderReviews(["a", "b", "c"], [3, 3, 9, 0, "1", 2.5]), ["c", "a", "b"]);
  assert.deepEqual(orderReviews(["a", "b"], null), ["a", "b"]);
});

test("input: craving and price levels are optional and checked", () => {
  assert.deepEqual(parseTakeInput({ craving: "  tacos ", priceLevels: [1, 1, 5, "2", 2] }), { craving: "tacos", priceLevels: [1, 2] });
  assert.deepEqual(parseTakeInput({ craving: "x".repeat(201) }), { craving: null, priceLevels: [] });
  assert.deepEqual(parseTakeInput(null), { craving: null, priceLevels: [] });
});

function geminiAnswer(payload: unknown) {
  return new Response(JSON.stringify({
    status: "completed",
    steps: [{ type: "model_output", content: [{ type: "text", text: JSON.stringify(payload) }] }],
  }));
}

/** A Gemini answer with both notes backed by the fictional place's own text. */
const notes = (over: Record<string, unknown> = {}) => ({
  whatItIs: "A small ramen spot with a rich broth.",
  whatItIsEvidence: ["A fictional ramen spot"],
  whyItSuitsYou: "You wanted cozy ramen, and you can eat in here.",
  whyEvidence: ["dineIn"],
  facts: [],
  reviewOrder: [],
  ...over,
});
const TEMPLATE = "Here's a ramen restaurant where you can eat in. Have a look at what Google and its reviewers say below.";
const gemini = (payload: unknown) => ({ key: "fake-gemini", model: "gemini-3.5-flash-lite", fetchFn: async () => geminiAnswer(payload) });

test("explain: a checked Gemini answer is used; a bad take falls back to the template", async () => {
  const good = gemini(notes({ facts: ["dineIn", "takeout"], reviewOrder: [2] }));
  const r = await explain(good, details(), noRange, 5000);
  assert.deepEqual(r.take, {
    // one text with both notes, for an app built before TASK-008
    text: "A small ramen spot with a rich broth. You wanted cozy ramen, and you can eat in here.",
    source: "ai",
    whatItIs: "A small ramen spot with a rich broth.",
    whyItSuitsYou: "You wanted cozy ramen, and you can eat in here.",
  });
  assert.deepEqual(r.why.map((f) => f.field), ["dineIn"]);

  const bad = gemini(notes({ whatItIs: "Open till midnight, mains 15.", whyItSuitsYou: "It costs 20 and closes late." }));
  assert.deepEqual((await explain(bad, details(), noRange, 5000)).take, { text: TEMPLATE, source: "template", whatItIs: TEMPLATE, whyItSuitsYou: null });

  const down = { ...good, fetchFn: async () => new Response("", { status: 503 }) };
  const f = await explain(down, details(), noRange, 5000);
  assert.equal(f.take.source, "template");
  assert.deepEqual(f.why, []);

  // no time left: Gemini isn't called
  let called = false;
  await explain({ ...good, fetchFn: async () => { called = true; return geminiAnswer({}); } }, details(), noRange, 100);
  assert.equal(called, false);
});

test("evidence: a note counts only with a passage from Google's own text about this place", async () => {
  const { backed, googleTexts } = await import("./take.ts");
  const d = details({
    editorialSummary: "A fictional ramen spot.",
    reviewSummary: { text: "People mention the “slow-cooked” pork broth.", disclosure: null },
    reviews: [{ authorName: "A", authorUri: null, authorPhotoUri: null, rating: 5, relativeTime: null, text: "The  spicy miso\nis the one to get.", mapsUri: null }],
  });
  assert.equal(googleTexts(d).length, 3);
  // word for word, whatever the case, quote marks, spacing, or an ellipsis around it
  for (const real of ["a fictional ramen spot", "\"A fictional ramen spot.\"", "the \"slow-cooked\" pork broth", "…spicy miso is the one to get…", "The spicy miso is the one"]) {
    assert.equal(backed([real], d, false), true, real);
  }
  for (const fake of [
    "a famous tonkotsu broth", // not in the text
    "ramen", // one word
    "spicy miso", // too short to show anything
    "ramen spot. People mention", // spans two separate texts
    "",
    7,
    null,
    { text: "A fictional ramen spot" },
  ]) {
    assert.equal(backed([fake], d, false), false, String(fake));
  }
  assert.equal(backed("A fictional ramen spot", d, false), false, "not a list");
  assert.equal(backed([], d, false), false);
  // only the first three items are read
  assert.equal(backed(["no", "nope", "never", "A fictional ramen spot"], d, false), false);
  // an attribute counts only where allowed ("Why it suits you"), and only when Places reports it true
  assert.equal(backed(["dineIn"], d, true), true);
  assert.equal(backed(["dineIn"], d, false), false);
  assert.equal(backed(["takeout"], d, true), false, "reported false");
  assert.equal(backed(["outdoorSeating"], d, true), false, "not reported");
  assert.equal(backed(["rating"], d, true), false, "a quantity is never evidence");
  // a place Google says nothing about: no passage can exist
  assert.equal(backed(["A fictional ramen spot"], details({ editorialSummary: null, reviews: [] }), false), false);
});

test("explain: each note stands or falls on its own checks", async () => {
  const logged: unknown[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => logged.push(...a);
  try {
    // "What it is" without real evidence: the template; a good "Why it suits you" stays, and the label says AI.
    const noQuote = await explain(gemini(notes({ whatItIsEvidence: ["a famous tonkotsu broth"] })), details(), noRange, 5000);
    assert.deepEqual(noQuote.take, {
      text: `${TEMPLATE} You wanted cozy ramen, and you can eat in here.`,
      source: "ai",
      whatItIs: TEMPLATE,
      whyItSuitsYou: "You wanted cozy ramen, and you can eat in here.",
    });
    // an attribute is not evidence for "What it is"
    assert.equal((await explain(gemini(notes({ whatItIsEvidence: ["dineIn"] })), details(), noRange, 5000)).take.whatItIs, TEMPLATE);

    // "Why it suits you" that breaks a word rule, or has no real evidence, is left out; "What it is" stays.
    for (const over of [
      { whyItSuitsYou: "It is cheap and open late." },
      { whyEvidence: ["takeout"] }, // Places reports takeout false
      { whyEvidence: ["they have a huge patio"] },
      { whyEvidence: [] },
      { whyEvidence: null },
      { whyItSuitsYou: 5 },
    ]) {
      const r = await explain(gemini(notes(over)), details(), noRange, 5000);
      assert.deepEqual(r.take, { text: "A small ramen spot with a rich broth.", source: "ai", whatItIs: "A small ramen spot with a rich broth.", whyItSuitsYou: null }, JSON.stringify(over));
    }

    // Gemini may say the data shows no fit: no "Why it suits you", and nothing is logged as dropped.
    logged.length = 0;
    const noFit = await explain(gemini(notes({ whyItSuitsYou: "  ", whyEvidence: [] })), details(), noRange, 5000);
    assert.equal(noFit.take.whyItSuitsYou, null);
    assert.equal(noFit.take.source, "ai");
    assert.deepEqual(logged, []);

    // A place Google says nothing about gets no AI "What it is", whatever Gemini writes.
    const bare = details({ editorialSummary: null, reviews: [] });
    const r = await explain(gemini(notes()), bare, noRange, 5000);
    assert.equal(r.take.whatItIs, TEMPLATE);
    // Dropped notes are logged as labels only, never the words.
    assert.ok(logged.length > 0 && logged.every((v) => /^place-details: (what-it-is|why-it-suits-you) dropped by checks$/.test(String(v))));
  } finally {
    console.error = orig;
  }
});

test("handle: the craving is never logged", async () => {
  const logged: unknown[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => logged.push(...a);
  try {
    const fetchFn = async (url: string) =>
      url.includes("places.googleapis.com") ? new Response(JSON.stringify({ id: "fake-1" })) : new Response("", { status: 500 });
    const res = await handle(
      new Request("http://localhost/place-details", {
        method: "POST",
        headers: { "Content-Type": "application/json", apikey: "k" },
        body: JSON.stringify({ placeId: "fake-1", craving: "secret fictional craving" }),
      }),
      { placesKey: "p", publishableKeys: "k", geminiKey: "g", quota: allowAll() },
      fetchFn,
    );
    assert.equal(res.status, 200);
    assert.equal((await res.json()).take.source, "template");
  } finally {
    console.error = orig;
  }
  assert.ok(!logged.some((v) => String(v).includes("secret")));
});

test("reviews reach Gemini whole, and only those that fit", async () => {
  const { wholeReviews, MAX_REVIEW_INPUT } = await import("./take.ts");
  const long = "x".repeat(MAX_REVIEW_INPUT - 10);
  const r = (text: string) => ({ authorName: "A", authorUri: null, authorPhotoUri: null, rating: 4, relativeTime: null, text, mapsUri: null });
  const out = wholeReviews([r(long), r("This is great, but not for vegans."), r("ok")]);
  assert.deepEqual(out.map((o) => o.number), [1, 3]); // review 2 doesn't fit whole, so it's left out
  assert.equal(out[0].text, long);
});

test("explain without a craving: the prompt asks for no craving, and a take that mentions one falls back", async () => {
  const sent: string[] = [];
  // Gemini answers with a "Why it suits you" every time, to show it is never used without a craving.
  const answering = (whatItIs: string) => ({
    key: "fake-gemini",
    model: "gemini-3.5-flash-lite",
    fetchFn: async (_url: string, init?: RequestInit) => {
      sent.push(String(init?.body ?? ""));
      return geminiAnswer(notes({ whatItIs }));
    },
  });
  const saved = { craving: null, priceLevels: [] };

  const clean = await explain(answering("A cozy ramen spot with a rich broth."), details(), saved, 5000);
  assert.deepEqual(clean.take, {
    text: "A cozy ramen spot with a rich broth.",
    source: "ai",
    whatItIs: "A cozy ramen spot with a rich broth.",
    whyItSuitsYou: null, // from Saved: only "What it is"
  });
  assert.ok(sent[0].includes("gave no craving"), "the no-craving prompt is sent");
  assert.ok(!sent[0].includes("suits the guest's craving"), "the craving prompt is not");

  for (const claim of [
    "This spot will satisfy your craving.",
    "This spot is exactly what you were looking for.",
    "It matches your mood with its warm room.",
    "Just what you wanted on a cold night.",
    "A perfect fit for you with its rich broth.",
  ]) {
    const claims = await explain(answering(claim), details(), saved, 5000);
    assert.equal(claims.take.source, "template", `a claim about a request nobody made is dropped: ${claim}`);
  }
  // Ordinary descriptions still pass.
  for (const ok of [
    "Known for a rich broth and a lively room.",
    "Locals like it for quick lunches and friendly staff.",
    "The broth is rich and your order arrives quickly.",
    "A cozy spot if you are looking for a quiet lunch.",
    "The crispy tofu is a perfect match for the tangy slaw.",
    "Try the rich broth if you crave something comforting.",
  ]) {
    assert.equal((await explain(answering(ok), details(), saved, 5000)).take.source, "ai", ok);
  }

  // With a craving, mentioning it is fine and the usual prompt is sent.
  const withCraving = await explain(answering("This spot will satisfy your craving."), details(), noRange, 5000);
  assert.equal(withCraving.take.whatItIs, "This spot will satisfy your craving.");
  assert.equal(withCraving.take.whyItSuitsYou, "You wanted cozy ramen, and you can eat in here.");
  assert.ok(sent[sent.length - 1].includes("suits the guest's craving"));
});
