# Handoff

## v0.4 · Step 8: TASK-009b saved addresses, built, draft PR, not reviewed (release v0.4.0)

- **Active:** TASK-009b (saved addresses, L3), branch `feat/task-009b-saved-addresses`, draft PR (see `gh pr list`). Approved by the maintainer (2026-12-01: "Approve, migration OK"); criteria in the [v0.4 execution plan](plans/v0.4-execution.md) step 8. **Built:** migration `20261202100000_saved_addresses.sql` (owner-only RLS, place ID + label only, one Home/one Work, max 10; DB tests) and the app (save a Google match from the location sheet, one-tap chips resolved fresh via `place-suggest`, remove in Profile). **Not done:** local Codex adversarial review (none yet), cloud Codex, **migration not yet applied to the hosted database** (his OK is given: apply it before trying the app live), live check in the emulator.
- **Last verified (PC, 2026-12-01 ~6:40 pm PST):** on this branch `flutter analyze` clean, `flutter test` 426 passed; `supabase test db` (local stack) 114 passed. Merged today, each after local and cloud Codex and CI on the maintainer's word: #66 ratings, #67 Saved layout, #68 Open now, #69 miles/km + slider (migration live), #70 location privacy grid (`places-search` v66 from `main`; golden `thai` PASS after the merge).
- **State:** hosted functions: `places-search` v66, `saved-places` v17, `place-details` v29 (all `main`). The maintainer's profile stores `distance_unit = miles` (set while testing).
- **Open problems (the maintainer's):**
  - **TASK-012, draft #64 `feat/task-012-checked-wants`:** behind `main` (needs a merge from `main`, then reviews and CI again). Daytime golden run on its old deploy: `taiwanese` PASS, `thai-patio` INCONCLUSIVE (outdoor seating "Google doesn't say" everywhere); whether that meets the criterion is his call.
  - Accepted residuals: profile saves can be overtaken by an older lost write (BACKLOG "Data integrity", now including the unit).
  - Unverified, seen once on the emulator: after system text went 2x → 1x, Home lost "Near you" and the open card.
  - Undecided: where "search anywhere" and "deeper understanding" ([BACKLOG](BACKLOG.md)) go in the order; deleting the remote branch `feat/address-suggestions`; `C:\Developer\Cravera-wt51` on the PC is locked.
- **Notes:** UI work stays on the current model, not Fable (maintainer). On the PC the Supabase CLI runs as `npx -y supabase@3.5.0`; the local stack needs Docker Desktop. Mac: Supabase CLI via Homebrew; Node 22 needs `--experimental-strip-types`; local reviews run `codex exec -s read-only`.
- **Next action:** run local Codex adversarial review on this branch (L3) and ask cloud Codex; fix findings; then `npx -y supabase@3.5.0 db push --remote` (dry run first), check the sheet's Save and chips live on the maintainer's account, and ask for "merge".
