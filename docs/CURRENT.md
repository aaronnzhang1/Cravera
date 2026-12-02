# Handoff

## v0.5 · TASK-015 F1 usernames and friend requests (release v0.5.0)

- **Plan:** [v0.5-profile-diet-friends](plans/v0.5-profile-diet-friends.md), approved 2026-12-01 with its friends migrations. Order: TASK-013 (done) → TASK-015 F1 → F2 (friends' places) → F3 (send a pick) → TASK-014 (diet, needs #64 first). Friends must be completely done before testing with generated fictional users.
- **Active:** F1 on `feat/task-015-f1-friends` (L3, draft). Built: `profiles.username` (set only by `set_username`, compare-and-set), `friendships` with RLS, five functions, the Friends page, the Username row in Profile, Privacy text. Rate limits: 20 sends an hour, 10 username changes per 10 min, in `quota_counters` via `private.take_quota` (maintainer chose this over an Edge Function: `consume_quota` answers only the service role).
- **Reviews:** round 1 (local Codex 6 findings, cloud Codex 2) and round 2 (local 5; cloud clean) all fixed with tests and triaged on the PR. Round 3 (local and cloud) asked on the round-2 fix head. A rename clears requests waiting for you (round 2), so nobody links old and new names.
- **Last verified (Mac, 2026-12-02 ~00:30 PST):** round-2 fix head: `supabase test db` 186 passed (67 friends tests; removing two access checks made 10 fail); `flutter analyze` clean; `flutter test` 445 passed. The crossed-request race was checked by hand with two sessions. **Not tried in the running app yet**: it needs the migration on the hosted database.
- **State:** hosted functions unchanged (`places-search` v67, `saved-places` v18, `place-details` v30, `place-suggest` v5). F1 changes no functions. v0.4.0 is not tagged (step 9 gates remain).
- **Release order for F1:** `supabase db push` of migration `20261204090000` (**needs the maintainer's OK**; this app build reads `profiles.username`, so the migration goes first), then the live check (two accounts: pick usernames, send, accept, remove), then merge.
- **Open problems (the maintainer's):**
  - **Phone install (asked 2026-12-01):** plug the iPhone in; Xcode signs with his free Apple ID; `flutter run --release` from `mobile/Cravera` (`.env` needed); reinstall every 7 days. Check the iOS Maps key allows bundle `com.cravera.app`.
  - **TASK-012, draft #64:** 70+ commits behind `main`; `thai-patio` INCONCLUSIVE is his call; TASK-014 needs it.
  - A second real account for the live check needs an email the built-in mailer accepts (team addresses).
  - Accepted residuals: profile saves after a lost answer (BACKLOG "Data integrity"). Unverified, seen once: after system text 2x → 1x, Home lost "Near you".
  - Undecided: "search anywhere" and "deeper understanding"; PRODUCT.md's stale roadmap table; deleting remote `feat/address-suggestions` and local `feat/task-007-nearest`; `C:\Developer\Cravera-wt51` is locked.
- **Notes:** UI work stays on the current model, not Fable. **Mac:** Colima + Docker CLI (Homebrew, 2026-12-01) run the local database: `colima start`, then `supabase db start` (database only) and `supabase test db`; `supabase db reset` reapplies migrations. Supabase CLI 3.4.0 via Homebrew. Local reviews: `codex exec -s read-only --ephemeral -C <repo> -o <out> - < <prompt file>`. Node 22 needs `--experimental-strip-types`. **PC:** `npx -y supabase@3.5.0` (`db push --remote`), Docker Desktop; write edit scripts with Write; `adb` from Git Bash needs `MSYS_NO_PATHCONV=1`.
- **Next action:** triage review round 3 on F1; then ask the maintainer for `db push`, run the live check in the simulator, and send the merge brief.
