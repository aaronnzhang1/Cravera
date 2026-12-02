# Handoff

## v0.4 · Step 8 done: saved addresses (#71), UI polish (#72) and 30 mi / 50 km distance (#73) merged (v0.4.0 not tagged yet: step 9 gates first)

- **Merged 2026-12-01 on the maintainer's "ok":** #71 (`2675907`), #72 (`8f92004`), #73 (`c6a79f5`). Hosted migrations `20261202100000` (saved addresses) and `20261202110000` (radius up to 50000) applied with `db push` before the merges; the remote is up to date. #72 and #73 had `main` merged in first; checks and CI passed on each head.
- **Live checks on the maintainer's account:** #71: save "Another place", chip, search from it, remove. #73: slider goes to 30 mi with end labels, "Save 30 mi" saved, Home reads "within 30 mi", a search returned an open pick. His profile now stores **30 mi** (was 12, which is no longer a slider stop). Saved's "Nearest first" menu sits at the right and opens (#72).
- **Daily place-pick limit reached 2026-12-01:** picking a suggestion answered 429 (`places.pick` 50 / `places.getPlace` 225 a day, `_shared/quota.ts`); the sheet shows it as "Couldn't find that place" (BACKLOG). It resets with the daily window.
- **Last verified (PC, 2026-12-01 ~9:15 pm PST):** `main` with all three: `flutter analyze` clean, `flutter test` 434 passed, `node --test` 278 passed, `supabase test db` 117 passed (local stack).
- **State:** hosted functions: `places-search` v67 (redeployed by the #73 merge, `MAX_RADIUS_M` 50000), `saved-places` v18, `place-details` v30, `place-suggest` v5.
- **Open problems (the maintainer's):**
  - **Handoff PR #74** (this file and BACKLOG, docs only): checks green, waiting for his merge.
  - **TASK-012, draft #64:** 71 commits behind `main` (checked 2026-12-01) (merge from `main`, then reviews and CI again); `thai-patio` INCONCLUSIVE is his call.
  - Accepted residuals: profile saves and named saved places after a lost answer (BACKLOG "Data integrity").
  - Unverified, seen once on the emulator: after system text went 2x → 1x, Home lost "Near you" and the open card.
  - Undecided: where "search anywhere" and "deeper understanding" ([BACKLOG](BACKLOG.md)) go; deleting the remote branch `feat/address-suggestions`; `C:\Developer\Cravera-wt51` on the PC is locked.
- **Notes:** UI work stays on the current model, not Fable (maintainer). On the PC the Supabase CLI runs as `npx -y supabase@3.5.0`; the local stack needs Docker Desktop. Edit scripts on the PC: write them with Write (heredocs drop backslashes). Mac: Supabase CLI via Homebrew; Node 22 needs `--experimental-strip-types`; local reviews run `codex exec -s read-only`.
- **Next action:** step 9, release gates, in the [v0.4 plan](plans/v0.4-execution.md) (scope it and get his approval first); or TASK-012 (#64, merge `main` in first) or the open problems above.
