// The golden set's checks on one live answer (see golden.mjs, which calls the live search and prints the
// result). Here on its own so the checks can be tested without the network.
//
// Returns null for a pass, a reason for a failure, or a reason starting "INCONCLUSIVE" when the answer can't
// show the thing either way.
export function check(c, body) {
  const results = body.results ?? [];
  if (results.length === 0) return "no results";
  const top = results.slice(0, c.top);
  const re = (s) => new RegExp(s, "i");
  if (c.matched && body.matched === false) return "answer says nothing fit";
  for (const r of top) {
    if (c.fit && r.fit !== c.fit) return `fit "${r.fit ?? "not judged"}" of ${r.name}`;
    const cuisine = r.cuisine ?? "";
    if (c.cuisine && !re(c.cuisine).test(cuisine)) return `cuisine "${cuisine}" of ${r.name}`;
    if (c.notCuisine && re(c.notCuisine).test(cuisine)) return `cuisine "${cuisine}" of ${r.name}`;
    if (c.notName && re(c.notName).test(r.name)) return `name ${r.name}`;
    if (c.maxPrice && r.priceLevel !== null && r.priceLevel > c.maxPrice) return `price ${r.priceLevel} of ${r.name}`;
  }
  // TASK-007: no place with the first one's fit (and, with maxPrice, in range) is nearer than it.
  if (c.nearest) {
    const first = results[0];
    if (!first.fit) return "not judged";
    if (first.fit === "partial" && results.some((r) => r.fit === "strong")) return `partial fit ${first.name} comes before a strong one`;
    const inRange = (r) => !c.maxPrice || r.priceLevel === null || r.priceLevel <= c.maxPrice;
    const nearer = results.find((r) => r.fit === first.fit && inRange(r) && r.distanceMeters < first.distanceMeters);
    if (nearer) return `${nearer.name} (${nearer.distanceMeters} m) is nearer than ${first.name} (${first.distanceMeters} m)`;
    const compared = results.some((r) => r !== first && r.fit === first.fit && inRange(r) && r.distanceMeters !== first.distanceMeters);
    if (!compared) return "INCONCLUSIVE: no other place with the same fit at another distance";
  }
  // TASK-012: the craving's needs were read; no place shown as a match is one Google says no for; no place
  // with the first one's fit has more needs confirmed than it; and Google confirms every expected need, by
  // name, for the first place. A closest-only answer, or a need Google doesn't confirm, proves nothing either
  // way: INCONCLUSIVE, never a pass.
  if (c.needs) {
    const read = body.intent?.needs ?? [];
    const unread = c.needs.filter((n) => !read.includes(n));
    if (unread.length > 0) return `the craving's needs were not read: ${unread.join(", ")}`;
    if (results.some((r) => !Array.isArray(r.checked) || r.checked.length !== read.length)) return "a place has no needs check";
    if (body.matched === false) return "INCONCLUSIVE: nothing matched; the closest places are shown";
    const yes = (r) => r.checked.filter((k) => k.state === "yes").length;
    const no = results.find((r) => r.checked.some((k) => k.state === "no"));
    if (no) return `${no.name} is shown as a match though Google says no`;
    const first = results[0];
    const better = results.find((r) => r.fit === first.fit && yes(r) > yes(first));
    if (better) return `${better.name} has more needs confirmed than ${first.name}`;
    const unconfirmed = c.needs.filter((n) => first.checked.find((k) => k.need === n)?.state !== "yes");
    if (unconfirmed.length > 0) return `INCONCLUSIVE: Google doesn't confirm ${unconfirmed.join(", ")} for ${first.name}`;
  }
  return null;
}
