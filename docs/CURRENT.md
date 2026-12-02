# Handoff

## v0.5 · TASK-013 Profile cleanup merged (#75); next: phone install, then Friends (TASK-015)

- **Plan:** [v0.5-profile-diet-friends](plans/v0.5-profile-diet-friends.md), approved 2026-12-01 ("remove home city, make dietary work, plan real friends … i approve of all plans"), friends migrations included. Order: TASK-013 (done) → TASK-015 F1/F2/F3 → TASK-014 (builds on TASK-012's checked needs in #64). Friends must be completely done before testing with generated fictional users.
- **Merged 2026-12-01 on the maintainer's "i approve of all merges":** #75 (`d3a8802`): home city gone from the app; Profile in groups (Account, Search, More, then Delete account). Migration `20261203090000` (empties `home_city`, revokes its grant, check keeps it empty) **applied to the hosted database** with `db push` before the merge. No functions changed, so none were redeployed. Local Codex r1–r3 triaged on the PR; cloud Codex clean on the final head.
- **Decided 2026-12-01:** Gemini stays on the free tier. Its paid tier, and spend decisions generally (TestFlight's $99/yr, an email domain), come at the very last step, before marketing.
- **Last verified (PC, 2026-12-01 ~10:30 pm PST):** #75 head `efdcb92`: `flutter analyze` clean, `flutter test` 435 passed, `supabase test db` 119 passed (local). Checked on his account in the emulator: new groups, no home city, new Privacy text.
- **State:** hosted functions: `places-search` v67, `saved-places` v18, `place-details` v30, `place-suggest` v5. v0.4.0 is not tagged (step 9 gates remain: Gradle bump, delete-account reconcile, iPhone pass, email, quotas down, golden set).
- **Open problems (the maintainer's):**
  - **This handoff PR #74:** `main` merged in (`f72e654`), so CI and cloud Codex run again; merge once clean (already approved).
  - **Phone install (asked 2026-12-01):** he's moving to the Mac, likely an iPhone. Free path: plug it in, Xcode signs with his free Apple ID (`flutter run --release` from `mobile/Cravera`, `.env` needed), and the app stops opening after 7 days until reinstalled. TestFlight needs the paid program (deferred). Check the iOS Maps key restriction allows bundle `com.cravera.app`. Android instead: `flutter build apk --release` (debug-key signed) over USB.
  - **TASK-012, draft #64:** 71+ commits behind `main`; `thai-patio` INCONCLUSIVE is his call; TASK-014 needs it.
  - Accepted residuals: profile saves and named saved places after a lost answer (BACKLOG "Data integrity").
  - Unverified, seen once: after system text went 2x → 1x, Home lost "Near you" and the open card.
  - Undecided: where "search anywhere" and "deeper understanding" go; the stale roadmap table in PRODUCT.md (offered to refresh); deleting remote `feat/address-suggestions`; `C:\Developer\Cravera-wt51` is locked.
- **Notes:** UI work stays on the current model, not Fable. PC: Supabase CLI is `npx -y supabase@3.5.0` (`db push --remote`), the local stack needs Docker Desktop; write edit scripts with Write (heredocs drop backslashes); PowerShell `Set-Content -Encoding utf8` adds a BOM; `adb` from Git Bash needs `MSYS_NO_PATHCONV=1`. Mac: Supabase CLI via Homebrew; Node 22 needs `--experimental-strip-types`; local reviews run `codex exec -s read-only`.
- **Next action:** merge #74 once clean; get the app onto his phone (above); then TASK-015 F1 (usernames and friendships, L3) on a new branch from `main`.
