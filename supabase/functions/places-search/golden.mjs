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
import { check } from "./golden-check.mjs";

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
