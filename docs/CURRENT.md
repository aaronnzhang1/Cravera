# Handoff

## v0.4 · Step 8: TASK-009b saved addresses, plan waiting for approval (release v0.4.0)

- **Active:** TASK-009b (saved addresses, L3), branch `feat/task-009b-saved-addresses` from `main`. **Plan written, not approved; its migration needs the maintainer's OK:** [v0.4 execution plan](plans/v0.4-execution.md) step 8. Stores only a Google place ID and the person's own label (coordinates and address text fetched fresh, per Google's terms); one-tap Home/Work chips in the location sheet resolved by `place-suggest`. Build nothing until he approves.
- **Last verified (PC, 2026-12-01 ~6:20 pm PST):** the location privacy grid merged (#70 at 3a185a7) after 4 local adversarial rounds (every outward request now follows only the ~1 km snapped spot; the exact circle applies to the app's answer only; Closer's dense-page "nothing closer" accepted in BACKLOG) and cloud Codex clean, CI green; `places-search` v66 from `main`, golden `thai` PASS after the merge (and `thai`, `hot-pot`, `late-fast-food` on v63–v65). Also merged today: #66, #67, #68, #69. `node --test` 279 (278 passed, 1 skipped) at 2429467; `flutter test` 421 at 78d5323 (app unchanged since).
- **State:** hosted functions: `places-search` v66, `saved-places` v17, `place-details` v29 (all `main`). The maintainer's profile stores `distance_unit = miles` (set while testing).
- **Open problems (the maintainer's):**
  - **TASK-012, draft #64 `feat/task-012-checked-wants`:** behind `main` (needs a merge from `main`, then reviews and CI again). Daytime golden run on its old deploy: `taiwanese` PASS, `thai-patio` INCONCLUSIVE (outdoor seating "Google doesn't say" everywhere); whether that meets the criterion is his call.
  - Accepted residuals: profile saves can be overtaken by an older lost write (BACKLOG "Data integrity", now including the unit).
  - Unverified, seen once on the emulator: after system text went 2x → 1x, Home lost "Near you" and the open card.
  - Undecided: where "search anywhere" and "deeper understanding" ([BACKLOG](BACKLOG.md)) go in the order; deleting the remote branch `feat/address-suggestions`; `C:\Developer\Cravera-wt51` on the PC is locked.
- **Notes:** UI work stays on the current model, not Fable (maintainer). On the PC the Supabase CLI runs as `npx -y supabase@3.5.0`; the local stack needs Docker Desktop. Mac: Supabase CLI via Homebrew; Node 22 needs `--experimental-strip-types`; local reviews run `codex exec -s read-only`.
- **Next action:** the maintainer's approval of TASK-009b's plan and his OK for its migration; then the migration and its database tests first.
