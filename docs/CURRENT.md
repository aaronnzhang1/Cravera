# Handoff

## v0.4 · TASK-011 Saved redesign, PR 1 of 3 (release v0.4.0)

- **Active:** TASK-011 PR 1 (ratings, the "been on" date, a revision), branch `feat/task-011-ratings`, draft PR, L3. Plan and criteria: [v0.4 execution plan](plans/v0.4-execution.md) step 7 (three PRs, approved 2026-12-01). Local Codex adversarial rounds 1–3 each "needs-attention", every finding fixed with a test (row id + revision on each write; a confirmed change sent against the row the screen showed; a note draft never overwrites a note changed elsewhere). **Round 3's fix (cc070c8) not reviewed by local Codex**; three rounds is CONTRIBUTING's limit, so more rounds are the maintainer's call. Cloud Codex: no issues on b0fc999, 366121b, b713f8b; asked on cc070c8.
- **Last verified (PC, 2026-12-01):** at cc070c8 `flutter analyze` clean, `flutter test` 397 passed; `supabase test db` on the local stack (CLI via `npx -y supabase@3.5.0`; Docker Desktop must be running) 91 passed at b0fc999 (migration unchanged since). Not tried in the app: the migration is not on the hosted database.
- **State:** `main` has TASK-007, TASK-008, Home v2 and everything before. After this PR: your own 1–5 stars on a been place, "Marked as been on <date>", and revision-checked Saved writes.
- **Open problems (the maintainer's):**
  - Apply the ratings migration to the hosted database (needs his word), then try ratings in the running app.
  - Round 1's deferred finding: an older app build writes without a revision, so it can overwrite newer edits or clear a rating. Harmless while no one else has the app; whether it becomes a release gate in BACKLOG.md is his call (fix: writes through an RPC that requires the revision, direct update grant revoked).
  - **TASK-012, draft `feat/task-012-checked-wants`:** six local adversarial rounds, round 6's fix unreviewed locally; cloud Codex clean and CI green on its head 543b7e9. Owed: a daytime `node supabase/functions/places-search/golden.mjs thai-patio taiwanese` (`taiwanese` is also TASK-007's last unticked box). `places-search` on the hosted project is that branch's deploy (v61); a merge to `main` replaces it. Waiting on his word to merge.
  - Unverified, seen once on the emulator: after system text went 2x → 1x, Home lost "Near you" and the open card.
  - Undecided: where "search anywhere" and "deeper understanding" ([BACKLOG](BACKLOG.md)) go in the order; deleting the remote branch `feat/address-suggestions`; `C:\Developer\Cravera-wt51` on the PC is locked.
- **Mac notes:** Supabase CLI via Homebrew; Node 22 needs `--experimental-strip-types` for the function tests; local reviews run `codex exec -s read-only` (no plugin there).
- **Next action:** the maintainer's answers above; then, if he agrees, apply the migration, try ratings in the emulator, and ask for "merge" on this PR. After that, TASK-011 PR 2 (the new Saved layout; check Google's cost of a photo per saved place first).
