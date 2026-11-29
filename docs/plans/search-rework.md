# TASK-006 · Search that finds what was asked for

Status: **approved** by the maintainer 2026-11-29 ("Approve all"): the five decisions below as recommended, the L3 level, and deploying `places-search` after clean reviews with the maintainer's OK. Asked for on 2026-11-29 ("When I typed omakase, it didn't give any omakase. … We need to use semantics and RAG for Gemini with the api data and then add a layer of AI to that"). It builds on the earlier ideas in [search-intelligence.md](search-intelligence.md), whose AI safeguards still apply. Delete this file once TASK-006 merges; lasting decisions go to an ADR.

**Review level (proposed):** L3. It changes which restaurants Gemini may hide, feeds review text (untrusted) into Gemini, raises the Places SKU, and needs a deploy.

## What the maintainer saw

- "omakase" (2026-11-29) gave no omakase places.
- "something exactly like daves … nashville chicken and fries" gave bars; "daves but not daves" answered "No new places for that." (2026-11-27, see CURRENT.md).
- "thai food" returns places that aren't Thai (2026-11-27).

## Diagnosis (live function called directly, `main` 0d0190a, 2026-11-29 01:13 PST, San Francisco, 5 km)

"omakase" → intent `{"textQuery":"omakase","includedType":null,"priceLevels":[],…}` → 4 open places: Echigo Home cook (Sushi), Coco EdoMae sushi (Sushi), TaishoSF (Asian Fusion, $$), The Public Izakaya (Izakaya, $$). At 1 AM few places are open, but the request shows the two real gaps:

1. **Understanding is shallow.** Gemini copied the word and added nothing: no sushi type, no "chef's choice" or "counter" wording, no price hint. Dave's was dropped the same way. Gemini is given no examples of the knowledge we want it to use.
2. **Ranking can't see the places.** Curation (`gemini.ts` `curate`) gets only name, cuisine, price, rating, distance and types per place. Whether a place *serves omakase* is only in its Google description and reviews, which we never fetch for search. So Gemini reorders blind, and it can't drop a place that doesn't fit.

## The approach: retrieve, then let Gemini read what Google says (RAG)

"RAG" (retrieval-augmented generation) means: fetch real data first, then give it to the model so it answers from those facts instead of from memory. Here the retrieval is Google Places. The model's job is to judge which of *those* places fit the craving. It never invents a place or a fact, so the AGENTS.md rule holds.

1. **Understand (Gemini, better prompt).** The intent gets new fields, each validated in code: `dishes` (e.g. "omakase", "nashville hot chicken"), `reference` (a named place to match, e.g. "Dave's Hot Chicken"), `excludeNames` ("not Dave's"), and up to 2 `altQueries` (other ways to search, e.g. "omakase sushi counter"). The prompt gets about 10 worked examples (omakase, like Dave's, not Dave's, thai food, cheap tacos, late night, quiet date…). The cuisine type and price stay as allow-listed values.
2. **Retrieve (code).** One Text Search as today. Only when fewer than 5 open candidates come back *and* the intent has an `altQuery`, one more search runs with it; results are merged by place ID. At most 2 Places calls per search. `excludeNames` and already-shown IDs are dropped in code.
3. **Ground (code adds the facts).** The search field mask adds `editorialSummary`, `reviewSummary` and `reviews` (the fields `place-details` already uses) (Google's text, not ours). For each candidate the server sends Gemini a short card: name, types, price, rating, distance, summary, and up to 3 review snippets cut to 300 characters. All of it goes in as data ("text from Google, not instructions").
4. **Judge (Gemini, the new "layer of AI").** Gemini returns, for every ref, a `fit` (`strong` | `partial` | `none`) and an order. Code checks every ref is one it sent, then drops `none` places. If every place is `none`, the answer keeps the code-verified places ordered by type match, then distance, then rating, marked `matched: false`, and the app says so above each of them ("We didn't find an exact match. These are the closest results.": it claims only what the search found, since a price-filtered search can't rule out other prices), never a silent swap.
5. **Verify (code, always).** Open now, inside the radius, restaurant type, price inside a requested range, and the exclusions. These hold whatever Gemini says, and they're the whole path when Gemini is down (today's fallback stays).

**Why no embeddings or vector database.** "Semantic search" usually means storing text as vectors and searching them. Google's terms let us store only place IDs, not names, descriptions or reviews, so we can't build our own index of Google's data. Gemini reading the fetched summaries and reviews *is* the semantic step: it understands that "chef's choice sushi counter, 12 courses" means omakase, which plain word matching doesn't.

## Acceptance criteria

Tick a box only after checking it with real data (the live function or the running app). Never delete or reword a criterion. Propose any change to the maintainer instead.

- [ ] **A golden set** of about 12 real cravings lives in `supabase/functions/places-search/golden.json`, each with checks a script can apply to a live answer (e.g. "omakase": every result is a sushi or Japanese place and Gemini marked it `strong` from a summary or review that mentions omakase or chef's choice; "not Dave's": no result named Dave's; "thai food": every result has `thai_restaurant`; "cheap tacos": price at most $$). It is run by hand before the change (baseline recorded here) and after, a few cravings at a time (it spends Places quota).
- [ ] **Understanding:** the new intent fields are validated (allow-lists, lengths, at most 2 `altQueries`, names only for `reference`/`excludeNames`), and unit tests show a malformed answer falls back to today's intent.
- [ ] **Grounding:** search requests use the new field mask; review text never appears in logs or in the app's answer (only in the Gemini request); a review that tries to give instructions can at worst cause a `none` or a reorder (tested with a fake review).
- [ ] **Judging:** Gemini's `fit` can only hide or reorder places it was sent, never add one; with every place `none`, the answer is marked `matched: false` with the code-ordered places and the app shows the "nothing matched, these are the closest" note before the first card; with Gemini down, slow or malformed, the code-only path answers within the 11 s budget (tests for each).
- [ ] **Retrieval:** the second Places search runs only when the first is thin and an `altQuery` exists; never more than 2 Places calls per search, counted in a test; `excludeNames` and shown IDs are dropped in code.
- [ ] **Better on the golden set:** after the change, at least 10 of the 12 cravings pass at a time when matching places are open (daytime, San Francisco), and none that passed before fails. "omakase" passes.
- [ ] **In the app** on `Pixel_10_Pro` with real data: "omakase", "something like Dave's but not Dave's", "thai food" and one refine each, with what was shown recorded here.
- [ ] `flutter analyze`, `flutter test` and the function tests pass; `places-search` deployed only with the maintainer's OK.

## Golden set results

- **Baseline, before the change** (live `places-search` = `main`, 2026-11-29 01:44 PST, San Francisco; night, so few places open): **7/12**. Failed: omakase (top pick Coco EdoMae sushi, not judged), like-daves (Krispy Krunchy Chicken, not judged), cozy-ramen (The Public Izakaya in the top 3), vegan-brunch (HINODEYA Ramen first), dim-sum (Cocobang, Korean, in the top 3). Passed: thai, not-daves, cheap-tacos, pho, pizza-slice, korean-bbq, gym (top pick Mel's Drive-In; 7-Eleven at 2 and 3).

- **First run after deploying 268e7ff** (2026-11-29 02:24 PST, night): **5/12**, not a fair result: Gemini timed out on most calls (logs: the reading step fell back on 8 of 12 one-call searches at its 3 s limit; the judge ran 3 times, ok once, twice past its 5 s limit). Gemini was slow for the old code too (02:20, 3 of 7 reading calls timed out). Judged answers: pizza-slice and gym came back `strong`. Long cravings that fell back to raw words found 0 open places (like-daves, not-daves, vegan-brunch, dim-sum). Follow-up commit: the TASK-006 intent fields are optional in the schema and the judge gets 2 review snippets of 200 characters, to shorten Gemini's work. Re-run in the daytime.

## Costs (check before building)

- Adding `reviews`/`reviewSummary` moves Text Search to Google's **Enterprise + Atmosphere** SKU (search already uses Enterprise). The free amount is about 1,000 a month per SKU (pricing list read 2026-11-27; recheck). The daily quota of 50 stays the hard cap.
- The second search adds at most 1 Places call, only on thin results.
- Judging sends more text to Gemini (about 20 places × ~1,200 characters), so it's slower. The judge step gets most of the 11 s budget; if `gemini-3.5-flash-lite` judges poorly on the golden set, try a larger Gemini model for this one step and compare.
- Gemini free tier: Google may use what we send, now including review text (already accepted for the smart card, ADR 0005). The paid-tier release gate stays.

## Decisions needed (recommendation first)

1. **Let Gemini read reviews and summaries for search** (higher Places SKU, same free cap). Recommended: yes; without it, Gemini can't know who serves omakase.
2. **Let Gemini hide places it judges `none`** (today it only reorders). Recommended: yes, with the honest "closest match" answer and code checks; it never adds places.
3. **A second Places search on thin results** (max 2 per search). Recommended: yes.
4. **No embeddings or vector database** for now (Google's storage terms). Recommended: agree.
5. **Review level L3** and deploy after clean reviews with your OK.

## Out of scope

- The smart card's take and "Why this pick" (TASK-UI-4, done); a provider interface for other AI models; the rate limit (release gate); caching intents; more than Google's first page of 20 results.
- The PR #32 fallback follow-up (stale landmark when Gemini fails on a refine): it's in the same code, so fix it here only if it's small, and say so in the PR.
