// TASK-006 golden set runner. Calls the LIVE places-search (spends Places
// quota: 1-2 calls per craving), so run it by hand, a few cravings at a time:
//
//   node golden.mjs                 every craving
//   node golden.mjs omakase thai    only these ids
//
// Reads SUPABASE_PUBLISHABLE_KEY from mobile/Cravera/.env, and SUPABASE_URL from
// there too or else from the app's constants (lib/core/constants.dart).
// Prints, per craving: PASS/FAIL (or INCONCLUSIVE when the nearest-first check
// had nothing to compare, or Google confirms a need for no place shown), the
// reason, and the top results with their needs check.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const here = dirname(fileURLToPath(import.meta.url));
const envText = readFileSync(join(here, "../../../mobile/Cravera/.env"), "utf8");
const env = Object.fromEntries(envText.split(/\r?\n/).filter((l) => /^\w+=/.test(l)).map((l) => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1).trim()]));
if (!env.SUPABASE_URL) {
  const constants = readFileSync(join(here, "../../../mobile/Cravera/lib/core/constants.dart"), "utf8");
  env.SUPABASE_URL = constants.match(/supabaseUrl = '([^']+)'/)?.[1];
}
const golden = JSON.parse(readFileSync(join(here, "golden.json"), "utf8"));
const only = process.argv.slice(2);
const cravings = golden.cravings.filter((c) => only.length === 0 || only.includes(c.id));

/** Google's own text about a place, from place-details (what the full page shows). */
async function googleText(placeId) {
  const res = await fetch(`${env.SUPABASE_URL}/functions/v1/place-details`, {
    method: "POST",
    headers: { "Content-Type": "application/json", apikey: env.SUPABASE_PUBLISHABLE_KEY },
    body: JSON.stringify({ placeId }),
  });
  if (!res.ok) return null;
  const d = await res.json();
  return [d.editorialSummary, d.reviewSummary?.text, ...(d.reviews ?? []).map((r) => r.text)].filter(Boolean).join(" \n ");
}

/** The evidence check, independent of the judge. */
async function checkEvidence(c, body) {
  if (!c.evidence) return null;
  for (const r of (body.results ?? []).slice(0, c.top)) {
    const text = await googleText(r.placeId);
    if (text === null) return `no details for ${r.name}`;
    if (!new RegExp(c.evidence, "i").test(text)) return `Google's text for ${r.name} doesn't mention ${c.evidence}`;
  }
  return null;
}

function check(c, body) {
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
  // TASK-012: the craving's needs were read; no place shown as a match is one Google says no for;
  // and no place with the first one's fit has more needs confirmed than it.
  if (c.needs) {
    const read = body.intent?.needs ?? [];
    const unread = c.needs.filter((n) => !read.includes(n));
    if (unread.length > 0) return `the craving's needs were not read: ${unread.join(", ")}`;
    if (results.some((r) => !Array.isArray(r.checked) || r.checked.length !== read.length)) return "a place has no needs check";
    if (body.matched !== false) {
      const yes = (r) => r.checked.filter((k) => k.state === "yes").length;
      const no = results.find((r) => r.checked.some((k) => k.state === "no"));
      if (no) return `${no.name} is shown as a match though Google says no`;
      const first = results[0];
      const better = results.find((r) => r.fit === first.fit && yes(r) > yes(first));
      if (better) return `${better.name} has more needs confirmed than ${first.name}`;
      if (yes(first) === 0) return "INCONCLUSIVE: Google confirms the need for no place shown";
    }
  }
  return null;
}

let passed = 0;
for (const c of cravings) {
  const res = await fetch(`${env.SUPABASE_URL}/functions/v1/places-search`, {
    method: "POST",
    headers: { "Content-Type": "application/json", apikey: env.SUPABASE_PUBLISHABLE_KEY },
    body: JSON.stringify({ query: c.query, ...golden.location, localHour: new Date().getHours(), closestOk: true }),
  });
  const body = res.ok ? await res.json() : { results: [] };
  const why = res.ok ? (check(c, body) ?? await checkEvidence(c, body)) : `status ${res.status}`;
  if (!why) passed++;
  const status = !why ? "PASS" : why.startsWith("INCONCLUSIVE") ? "INCONCLUSIVE" : "FAIL";
  console.log(`${status} ${c.id}${why ? ` (${why})` : ""}${body.matched === false ? " [closest only]" : ""}`);
  for (const r of (body.results ?? []).slice(0, 3)) {
    console.log(`     ${r.name} | ${r.cuisine ?? "-"} | ${"$".repeat(r.priceLevel ?? 0) || "-"} | ${(r.distanceMeters / 1000).toFixed(1)} km${r.fit ? ` | ${r.fit}` : ""}${r.checked ? ` | ${r.checked.map((k) => k.text).join("; ")}` : ""}`);
  }
}
console.log(`${passed}/${cravings.length} passed, ${new Date().toLocaleString()}`);
