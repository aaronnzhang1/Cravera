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
    "More at example.dev today.", // a bare domain
    "There are a couple of tables.", // a quantity without a number word (adversarial round 1 on #63)
    "Go as a pair.",
    "Try the double burger.",
    "The meal is complimentary.", // a price without a price word
    "Kids eat free.",
    "Dessert is on the house.",
    "You pay at the counter.",
    "Service runs from dusk to dawn.", // hours without an hours word
    "Fresh bread daily.",
    "The spicy ramen is charge-free.", // adversarial round 2 on #63: "free" after any other word
    "There is no charge for extra noodles.",
    "They serve spicy ramen on Monday.", // a day
    "The ramen comes in a trio.", // a quantity noun
    "Locals order lots of sides.",
    "Reviewers like many dishes.",
    "Everything here suits all tastes.",
    "A. B. C. D.", // too many sentences
    "x".repeat(281), // too long
    "",
    42,
    null,
  ]) {
    assert.equal(checkTake(bad), null, String(bad));
  }
  // "free" after a hyphen is a diet, not a price.
  assert.equal(checkTake("Some gluten-free dishes."), "Some gluten-free dishes.");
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

const review = (text: string) => ({ authorName: "A", authorUri: null, authorPhotoUri: null, rating: 4, relativeTime: null, text, mapsUri: null });

/** The fictional place with enough of Google's text to write a note from. */
const rich = (over: Partial<Details> = {}): Details =>
  details({
    editorialSummary: "A fictional ramen spot with a rich broth and a cozy, lively room.",
    reviews: [
      review("Great broth and friendly staff. The spicy miso is the one to get."),
      review("Too salty for me, but the crispy tofu with tangy slaw was a comforting, quick lunch in a quiet corner."),
    ],
    ...over,
  });

/** A Gemini answer with both notes written in the fictional place's own words. */
const notes = (over: Record<string, unknown> = {}) => ({
  whatItIs: "A cozy ramen spot known for its rich broth.",
  whyItSuitsYou: "You wanted cozy ramen, and reviewers praise the broth here.",
  facts: [],
  reviewOrder: [],
  ...over,
});
const TEMPLATE = "Here's a ramen restaurant where you can eat in. Have a look at what Google and its reviewers say below.";
const gemini = (payload: unknown) => ({ key: "fake-gemini", model: "gemini-3.5-flash-lite", fetchFn: async () => geminiAnswer(payload) });

test("explain: a checked Gemini answer is used; a bad take falls back to the template", async () => {
  const good = gemini(notes({ facts: ["dineIn", "takeout"], reviewOrder: [2] }));
  const r = await explain(good, rich(), noRange, 5000);
  assert.deepEqual(r.take, {
    // one text with both notes, for an app built before TASK-008
    text: "A cozy ramen spot known for its rich broth. You wanted cozy ramen, and reviewers praise the broth here.",
    source: "ai",
    whatItIs: "A cozy ramen spot known for its rich broth.",
    whyItSuitsYou: "You wanted cozy ramen, and reviewers praise the broth here.",
    notMentioned: [],
  });
  assert.deepEqual(r.why.map((f) => f.field), ["dineIn"]);

  const bad = gemini(notes({ whatItIs: "Open till midnight, mains 15.", whyItSuitsYou: "It costs 20 and closes late." }));
  assert.deepEqual((await explain(bad, rich(), noRange, 5000)).take, { text: TEMPLATE, source: "template", whatItIs: TEMPLATE, whyItSuitsYou: null, notMentioned: [] });

  const down = { ...good, fetchFn: async () => new Response("", { status: 503 }) };
  const f = await explain(down, rich(), noRange, 5000);
  assert.equal(f.take.source, "template");
  assert.deepEqual(f.why, []);

  // no time left: Gemini isn't called
  let called = false;
  await explain({ ...good, fetchFn: async () => { called = true; return geminiAnswer({}); } }, rich(), noRange, 100);
  assert.equal(called, false);
});

test("grounding: a note may name only what this place's own data names (adversarial round 1 on #63)", async () => {
  const { ground, lemmas, placeWords } = await import("./take.ts");
  const same = (a: string, b: string) => lemmas(a).some((l) => lemmas(b).includes(l));
  // a word meets its own plural and possessive
  for (const [a, b] of [["noodles", "noodle"], ["dishes", "dish"], ["boxes", "box"], ["chef's", "chef"], ["broths", "broth"]]) {
    assert.ok(same(a, b), `${a} / ${b}`);
  }
  // and no other word, however alike (adversarial round 2 on #63: "fried chicken" is not "fries")
  for (const [a, b] of [["fried", "fries"], ["fried", "fry"], ["spicy", "spice"], ["grilled", "grill"], ["wine", "win"], ["wines", "win"], ["bare", "bar"], ["bars", "bare"], ["glass", "gla"], ["is", "i"], ["l'orange", "l'ail"], ["l'orange", "l"], ["d'anjou", "d'or"]]) {
    assert.ok(!same(a, b), `${a} / ${b}`);
  }
  const place = placeWords(rich());

  // every describing word is Google's: kept whole
  for (const ok of [
    "A cozy ramen spot known for its rich broth.",
    "Reviewers like the spicy miso and the friendly staff.",
    "It's a lively room, and reviewers praise the crispy tofu with tangy slaw!",
    "You can eat in, and the broth is rich.", // "eat in" is our wording of dineIn, which Places reports true
    "They deliver ramen.", // delivery is true
  ]) {
    assert.equal(ground(ok, place, true), ok, ok);
  }

  // a word Google's text doesn't have: that sentence goes, the others stay
  assert.equal(
    ground("A cozy spot with a rich broth. The staff keep a dedicated gluten-free fryer. Reviewers like the spicy miso.", place, true),
    "A cozy spot with a rich broth. Reviewers like the spicy miso.",
  );
  for (const invented of [
    "The staff keep a dedicated gluten-free fryer.", // the reviewer's example
    "A cozy ramen spot with a famous tonkotsu broth.",
    "Rich broth, a lively room and a huge patio.",
    "A cozy ramen spot with takeout.", // Places reports takeout false, and no review mentions it
    "A cozy ramen spot with outdoor seating.", // not reported at all
    "A romantic ramen spot with rich broth.", // a feeling nobody described
    // adversarial round 2 on #63: plain words must not add a claim of their own
    "Locals rave about the spicy miso.", // who says so
    "This cozy ramen spot has lots of options.", // how much
    "The spicy miso and fries are great.", // the data says "crispy tofu", never fries
    "Spice fans like the rich broth.", // "spicy" in the data is not "spice"
    // adversarial round 3 on #63: no quantity or comparison from the plain words
    "Get more rich broth here.",
    "There is much rich broth.",
    "Try another rich broth.",
    "The only cozy ramen spot.",
    "Some reviewers like the rich broth.",
  ]) {
    assert.equal(ground(invented, place, true), null, invented);
  }
  // an attribute's words count only when Places reports it true
  assert.equal(ground("A cozy ramen spot with takeout.", placeWords(rich({ attributes: { takeout: true } })), true), "A cozy ramen spot with takeout.");

  // a word with an apostrophe inside is one word (adversarial round 6 on #63: "à l'orange" must not allow "à l'ail")
  const bistro = placeWords(details({ editorialSummary: "A fictional bistro that serves duck à l'orange.", reviews: [], typeName: "French Restaurant" }));
  assert.equal(ground("The bistro serves duck à l'orange.", bistro, false), "The bistro serves duck à l'orange.");
  assert.equal(ground("The bistro serves duck à l'ail.", bistro, false), null);
  assert.equal(ground("The bistro's duck is good.", bistro, false), "The bistro's duck is good.", "a possessive is still undone");

  // never the first person, even when a review supplies the words (seen live on #63)
  const eaten = placeWords(rich({ reviews: [review("The har gow were our favorite dumplings. I think we had the best table, and my broth was rich.")] }));
  assert.equal(ground("The har gow were our favorite dumplings. Reviewers mention the rich broth.", eaten, true), "Reviewers mention the rich broth.");
  for (const copied of ["I think you will like the rich broth.", "We had the rich broth and the dumplings.", "My broth was rich.", "The dumplings were a favorite of ours."]) {
    assert.equal(ground(copied, eaten, true), null, copied);
  }

  // nothing of the place in it: an opinion about nothing isn't a note
  assert.equal(ground("A great spot you will really like.", place, true), null);
  assert.equal(ground("A great ramen spot.", place, true), null, "a single word of the place's is too little");

  // words about what the guest wants are plain only when a craving was sent (adversarial round 3 on #63)
  const wish = "This cozy ramen spot is the answer to what you crave.";
  assert.equal(ground(wish, place, true), wish);
  assert.equal(ground(wish, place, false), null);
  assert.equal(ground("A cozy ramen spot. It suits your mood.", place, false), "A cozy ramen spot.");
  // even when a review of the place uses those words (adversarial round 4 on #63)
  const moody = placeWords(rich({ reviews: [review("The cozy ramen spot can suit a quiet mood, whatever you crave or want.")] }));
  assert.equal(ground("This cozy ramen spot will suit the mood you are in. The broth is rich.", moody, false), "The broth is rich.");
  assert.equal(ground("Cozy ramen for whatever you crave.", moody, false), null);
  // a possessive or a plural is the same word (adversarial round 5 on #63)
  const craved = placeWords(rich({ reviews: [review("This spicy ramen satisfies a craving, whatever your moods.")] }));
  assert.equal(ground("A craving's perfect match is this spicy ramen. The broth is rich.", craved, false), "The broth is rich.");
  assert.equal(ground("Spicy ramen for your moods.", craved, false), null);
  assert.equal(ground("Reviewers' pick is the spicy ramen.", craved, false), "Reviewers' pick is the spicy ramen.", "a possessive plain word is still plain");
  assert.equal(ground("This cozy ramen spot will suit the mood you are in.", moody, true), "This cozy ramen spot will suit the mood you are in.");

  // a place Google says nothing about has only its type and attributes
  const bare = placeWords(details({ editorialSummary: null, reviewSummary: null, reviews: [] }));
  assert.equal(ground("A cozy ramen spot known for its rich broth.", bare, true), null);
  assert.equal(ground("A ramen restaurant where they deliver.", bare, true), "A ramen restaurant where they deliver.");
});

test("explain: each note stands or falls on its own checks", async () => {
  const logged: unknown[] = [];
  const orig = console.error;
  console.error = (...a: unknown[]) => logged.push(...a);
  try {
    // "What it is" names something Google's text doesn't: the template; a good "Why it suits you" stays, and the label says AI.
    const invented = await explain(gemini(notes({ whatItIs: "A famous spot for tonkotsu." })), rich(), noRange, 5000);
    assert.deepEqual(invented.take, {
      text: `${TEMPLATE} You wanted cozy ramen, and reviewers praise the broth here.`,
      source: "ai",
      whatItIs: TEMPLATE,
      whyItSuitsYou: "You wanted cozy ramen, and reviewers praise the broth here.",
      notMentioned: [],
    });

    // "Why it suits you" that breaks a word rule, or names what the data doesn't, is left out; "What it is" stays.
    for (const whyItSuitsYou of [
      "It is cheap and open late.",
      "You wanted vegan ramen, and this spot has vegan broth.", // "vegan" is in neither the craving nor the data
      "You will like the huge patio.",
      "A great pick for you.", // says nothing about the place
      5,
    ]) {
      const r = await explain(gemini(notes({ whyItSuitsYou })), rich(), noRange, 5000);
      assert.deepEqual(r.take, { text: "A cozy ramen spot known for its rich broth.", source: "ai", whatItIs: "A cozy ramen spot known for its rich broth.", whyItSuitsYou: null, notMentioned: [] }, String(whyItSuitsYou));
    }

    // One invented sentence is removed; the rest of the note is kept.
    const part = await explain(gemini(notes({ whyItSuitsYou: "Reviewers praise the rich broth. There is a dedicated gluten-free fryer." })), rich(), noRange, 5000);
    assert.equal(part.take.whyItSuitsYou, "Reviewers praise the rich broth.");

    // Gemini may say the data shows no fit: no "Why it suits you", and nothing is logged as dropped.
    logged.length = 0;
    const noFit = await explain(gemini(notes({ whyItSuitsYou: "  " })), rich(), noRange, 5000);
    assert.equal(noFit.take.whyItSuitsYou, null);
    assert.equal(noFit.take.source, "ai");
    assert.deepEqual(logged, []);

    // A place Google says nothing about gets no AI note in words it has no data for.
    const bare = details({ editorialSummary: null, reviews: [] });
    const r = await explain(gemini(notes()), bare, noRange, 5000);
    assert.deepEqual(r.take, { text: TEMPLATE, source: "template", whatItIs: TEMPLATE, whyItSuitsYou: null, notMentioned: [] });
    // Dropped notes are logged as labels only, never the words.
    assert.equal(logged.length, 2);
    assert.ok(logged.every((v) => /^place-details: (what-it-is|why-it-suits-you) dropped by checks$/.test(String(v))));
  } finally {
    console.error = orig;
  }
});

test("why it suits you may use the guest's own words; the card says which ones Google's data lacks (maintainer, 2026-11-30)", async () => {
  const { groundNote, guestWords, notMentioned, placeWords } = await import("./take.ts");
  const place = placeWords(rich());
  const quiet = "a quiet romantic spot for ramen";

  // the guest's word, which the data lacks, may be used; it is reported as borrowed
  assert.deepEqual(
    groundNote("You wanted a romantic spot for ramen, and reviewers mention the rich broth. Reviews don't mention whether it is romantic.", place, true, guestWords(quiet)),
    { text: "You wanted a romantic spot for ramen, and reviewers mention the rich broth. Reviews don't mention whether it is romantic.", borrowed: ["romantic"] },
  );
  // a word in both the craving and the data is not borrowed
  assert.deepEqual(groundNote("You wanted a quiet spot, and reviewers mention a quiet corner and rich broth.", place, true, guestWords(quiet))?.borrowed, []);
  // a word in neither is still not allowed
  assert.equal(groundNote("You wanted ramen, and the rich broth comes with a huge terrace.", place, true, guestWords(quiet)), null);
  // "What it is" never borrows: it describes the place in the place's words only
  assert.equal(groundNote("A romantic ramen spot with rich broth.", place, true), null);
  // the borrowed words alone are not enough: the note must still use the place's own
  assert.equal(groundNote("You wanted a romantic spot.", place, true, guestWords(quiet)), null);

  // sensitive words: never because the guest asked
  const diet = "vegan gluten-free ramen with parking for my kids and dog";
  for (const claim of [
    "You wanted vegan ramen, and this ramen spot has vegan broth.",
    "The rich broth is gluten-free.",
    "There is parking by this cozy ramen spot.",
    "Kids like the rich broth and the cozy room.",
    "Your dog can join you at this cozy ramen spot.",
  ]) {
    assert.equal(groundNote(claim, place, true, guestWords(diet)), null, claim);
  }
  // ...only when the place's own data says so (a review, or an attribute Places reports true)
  const veg = placeWords(rich({ attributes: { servesVegetarianFood: true, delivery: true }, reviews: [review("Great vegan broth and easy parking.")] }));
  assert.ok(groundNote("You wanted vegan ramen, and reviewers mention the vegan broth and parking.", veg, true, guestWords(diet)));
  assert.ok(groundNote("There are vegetarian options, and they deliver the rich broth.", veg, true, guestWords("vegetarian delivery")));

  // what the card must say it can't confirm: sensitive words the data lacks, always; then what the note borrowed
  assert.deepEqual(notMentioned(diet, place, []), ["vegan", "gluten", "parking", "kids"]); // capped at four, in the guest's order
  assert.deepEqual(notMentioned(diet, veg, []), ["gluten", "kids", "dog"]);
  assert.deepEqual(notMentioned(quiet, place, ["romantic"]), ["romantic"]);
  assert.deepEqual(notMentioned("cozy ramen", place, []), []);
  assert.deepEqual(notMentioned(null, place, []), []);
  assert.deepEqual(notMentioned("vegan vegan ramen", place, ["vegan"]), ["vegan"], "listed once");
});

test("explain: the answer carries what Google's data doesn't mention, with or without Gemini", async () => {
  const asked = { craving: "a romantic vegan ramen spot", priceLevels: [] };
  const r = await explain(gemini(notes({ whyItSuitsYou: "You wanted a romantic ramen spot, and reviewers mention the cozy room and rich broth." })), rich(), asked, 5000);
  assert.deepEqual(r.take, {
    text: "A cozy ramen spot known for its rich broth. You wanted a romantic ramen spot, and reviewers mention the cozy room and rich broth. Google's data for this place doesn't mention: vegan, romantic.",
    source: "ai",
    whatItIs: "A cozy ramen spot known for its rich broth.",
    whyItSuitsYou: "You wanted a romantic ramen spot, and reviewers mention the cozy room and rich broth.",
    notMentioned: ["vegan", "romantic"],
  });

  // Gemini claims the sensitive word anyway: that note is left out, and the card still says it can't confirm it
  const claimed = await explain(gemini(notes({ whyItSuitsYou: "You wanted vegan ramen, and this cozy ramen spot is vegan." })), rich(), asked, 5000);
  assert.equal(claimed.take.whyItSuitsYou, null);
  assert.deepEqual(claimed.take.notMentioned, ["vegan"]);

  // Gemini down: the template, and the same caution
  const down = { key: "fake-gemini", model: "gemini-3.5-flash-lite", fetchFn: async () => new Response("", { status: 503 }) };
  const f = await explain(down, rich(), asked, 5000);
  assert.deepEqual(f.take, { text: `${TEMPLATE} Google's data for this place doesn't mention: vegan.`, source: "template", whatItIs: TEMPLATE, whyItSuitsYou: null, notMentioned: ["vegan"] });
  assert.deepEqual((await explain(null, rich(), asked, 5000)).take.notMentioned, ["vegan"]);

  // no craving, nothing to confirm
  assert.deepEqual((await explain(down, rich(), { craving: null, priceLevels: [] }, 5000)).take.notMentioned, []);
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

  const clean = await explain(answering("A cozy ramen spot with a rich broth."), rich(), saved, 5000);
  assert.deepEqual(clean.take, {
    text: "A cozy ramen spot with a rich broth.",
    source: "ai",
    whatItIs: "A cozy ramen spot with a rich broth.",
    whyItSuitsYou: null, // from Saved: only "What it is"
    notMentioned: [],
  });
  assert.ok(sent[0].includes("gave no craving"), "the no-craving prompt is sent");
  assert.ok(!sent[0].includes("suits the guest's craving"), "the craving prompt is not");

  for (const claim of [
    // each would pass the grounding check: only the craving claim stops it
    "This ramen spot with rich broth is the answer to your craving.",
    "This cozy ramen spot is exactly what you were looking for.",
    "It matches your mood with its cozy room and rich broth.",
    "Rich broth and a cozy room, just what you wanted.",
    "A perfect fit for you with its rich broth and cozy room.",
    // adversarial round 3 on #63: wordings the craving patterns don't know still say what the guest wants
    "This cozy ramen spot is the answer to what you crave.",
    "A cozy ramen spot if you are looking for a quiet lunch.",
    "Try the rich broth if you crave something comforting.",
    "Rich broth to suit a cozy mood.",
  ]) {
    const claims = await explain(answering(claim), rich(), saved, 5000);
    assert.equal(claims.take.source, "template", `a claim about a request nobody made is dropped: ${claim}`);
  }
  // Ordinary descriptions still pass.
  for (const ok of [
    "Known for a rich broth and a lively room.",
    "Reviewers like it for a quick lunch and friendly staff.",
    "A cozy spot for a quiet lunch.",
    "The crispy tofu is a perfect match for the tangy slaw.",
    "Try the rich broth, a comforting pick.",
  ]) {
    assert.equal((await explain(answering(ok), rich(), saved, 5000)).take.source, "ai", ok);
  }

  // A review's own craving words don't lend themselves to a saved place's note; the rest of the note stays (adversarial round 4 on #63).
  const moody = rich({ reviews: [review("The cozy ramen spot can suit a quiet mood.")] });
  const fromSaved = await explain(answering("This cozy ramen spot will suit the mood you are in. The broth is rich."), moody, saved, 5000);
  assert.deepEqual(fromSaved.take, { text: "The broth is rich.", source: "ai", whatItIs: "The broth is rich.", whyItSuitsYou: null, notMentioned: [] });

  // With a craving, mentioning it is fine and the usual prompt is sent.
  const withCraving = await explain(answering("This ramen spot with rich broth is the answer to your craving."), rich(), noRange, 5000);
  assert.equal(withCraving.take.whatItIs, "This ramen spot with rich broth is the answer to your craving.");
  assert.equal(withCraving.take.whyItSuitsYou, "You wanted cozy ramen, and reviewers praise the broth here.");
  assert.ok(sent[sent.length - 1].includes("suits the guest's craving"));
});
