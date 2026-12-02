# Handoff

## v0.5 plan approved: TASK-013 Profile cleanup in review (#75); then Friends (TASK-015), then working diet (TASK-014)

- **Plan:** [v0.5-profile-diet-friends](plans/v0.5-profile-diet-friends.md), approved 2026-12-01 ("remove home city, make dietary work, plan real friends … i approve of all plans"), friends migrations included. Order: TASK-013 → TASK-015 F1/F2/F3 → TASK-014 (builds on TASK-012's checked needs in #64). Friends must be completely done before testing with generated fictional users.
- **Decided 2026-12-01:** Gemini stays on the free tier. Its paid tier, and spend decisions generally, come at the very last step, after the app is done and before marketing. Email setup (SMTP and a domain) waits for that point too; the confirm-link fix is code and can go earlier.
- **Active: TASK-013, #75 (L3: migration), branch `feat/task-013-profile-cleanup`, head `efdcb92`.** Home city removed from the app. Migration `20261203090000` empties `home_city`, revokes its grant and adds a check (**not applied to the hosted database**; needs his word). Profile groups: Account, Search, More, then Delete account. Local Codex: r1 P2 fixed, r2 P2 fixed (the migration), r3 adversarial medium (older builds' home-city editor is refused) **accepted as designed; needs his agreement on the PR**. Cloud Codex asked on `efdcb92`. CI green. Checked on his account in the emulator (`6d3e9b0`).
- **Last verified (PC, 2026-12-01 ~10 pm PST):** #75 head: `flutter analyze` clean, `flutter test` 435 passed, `supabase test db` 119 passed (local, migration applied). `main` at resume: analyze clean, 434 tests passed.
- **State:** hosted functions unchanged: `places-search` v67, `saved-places` v18, `place-details` v30, `place-suggest` v5. v0.4.0 is not tagged (step 9 gates remain: Gradle bump, delete-account reconcile, iPhone pass, email, quotas down, golden set).
- **Open problems (the maintainer's):**
  - **Handoff PR #74** (docs: this file, BACKLOG, v0.5 plan): checks green, waiting for his merge.
  - **#75:** agree to the r3 triage, then `db push` and "merge" once cloud Codex is clean.
  - **TASK-012, draft #64:** 71 commits behind `main`; `thai-patio` INCONCLUSIVE is his call. TASK-014 needs it.
  - Accepted residuals: profile saves and named saved places after a lost answer (BACKLOG "Data integrity").
  - Unverified, seen once: after system text went 2x → 1x, Home lost "Near you" and the open card.
  - Undecided: where "search anywhere" and "deeper understanding" go; the stale roadmap table in PRODUCT.md (offered to refresh); deleting remote `feat/address-suggestions`; `C:\Developer\Cravera-wt51` is locked.
- **Notes:** UI work stays on the current model, not Fable. PC: Supabase CLI is `npx -y supabase@3.5.0`, the local stack needs Docker Desktop; write edit scripts with Write (heredocs drop backslashes); PowerShell `Set-Content -Encoding utf8` adds a BOM; `adb` from Git Bash needs `MSYS_NO_PATHCONV=1`. Mac: Supabase CLI via Homebrew; Node 22 needs `--experimental-strip-types`; local reviews run `codex exec -s read-only`.
- **Next action:** handle cloud Codex on #75; then TASK-015 F1 (usernames and friendships, L3) on a new branch from `main`.
