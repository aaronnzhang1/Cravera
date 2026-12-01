// The golden set's own checks (golden-check.mjs), on made-up answers: a green result must mean what the plan says.
// Run from the repo root: node --test supabase/functions/places-search/golden-check.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
// @ts-ignore: a plain module, shared with the runner script.
import { check } from "./golden-check.mjs";

const need = (n: string, state: string) => ({ need: n, state, text: "" });
const place = (name: string, checked: { need: string; state: string }[], over: Record<string, unknown> = {}) =>
  ({ name, cuisine: "Ramen Restaurant", priceLevel: 2, distanceMeters: 500, fit: "strong", checked, ...over });
const craving = { id: "veg-ramen-to-go", query: "vegetarian ramen to go", top: 1, needs: ["servesVegetarianFood", "takeout"] };
const answer = (results: unknown[], over: Record<string, unknown> = {}) => ({ results, intent: { needs: ["takeout", "servesVegetarianFood"] }, ...over });
const both = [need("takeout", "yes"), need("servesVegetarianFood", "yes")];

test("needs: a pass only when Google confirms every expected need for the first place (adversarial round 6 on #64)", () => {
  assert.equal(check(craving, answer([place("A", both), place("B", [need("takeout", "yes"), need("servesVegetarianFood", "unknown")])])), null);
  // One of the two confirmed is not a pass.
  const one = check(craving, answer([place("A", [need("takeout", "yes"), need("servesVegetarianFood", "unknown")])]));
  assert.match(one, /^INCONCLUSIVE: Google doesn't confirm servesVegetarianFood for A$/);
  assert.match(check(craving, answer([place("A", [need("takeout", "unknown"), need("servesVegetarianFood", "unknown")])])), /^INCONCLUSIVE: Google doesn't confirm servesVegetarianFood, takeout for A$/);
  // A closest-only answer shows nothing about the needs either way.
  assert.match(check(craving, answer([place("A", [need("takeout", "no"), need("servesVegetarianFood", "yes")])], { matched: false })), /^INCONCLUSIVE: nothing matched/);
});

test("needs: the failures", () => {
  // A place shown as a match though Google says no.
  assert.match(check(craving, answer([place("A", both), place("B", [need("takeout", "no"), need("servesVegetarianFood", "yes")])])), /^B is shown as a match though Google says no$/);
  // A place of the same fit with more confirmed comes later.
  assert.match(check(craving, answer([place("A", [need("takeout", "yes"), need("servesVegetarianFood", "unknown")]), place("B", both)])), /^B has more needs confirmed than A$/);
  // ...but a partial fit with more confirmed rightly comes after a strong one (then the first is merely unconfirmed).
  assert.match(check(craving, answer([place("A", [need("takeout", "yes"), need("servesVegetarianFood", "unknown")]), place("B", both, { fit: "partial" })])), /^INCONCLUSIVE/);
  // The craving's needs weren't read, or a place carries no check.
  assert.match(check(craving, { results: [place("A", both)], intent: { needs: ["takeout"] } }), /^the craving's needs were not read: servesVegetarianFood$/);
  assert.match(check(craving, answer([place("A", both), { name: "B", cuisine: "Ramen Restaurant", priceLevel: 2, fit: "strong" }])), /^a place has no needs check$/);
  assert.equal(check(craving, answer([])), "no results");
});
