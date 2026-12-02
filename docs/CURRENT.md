# Handoff

## v0.4 · Step 8: TASK-009b saved addresses in review; UI polish and 50 km distance PRs open (release v0.4.0)

- **Active:** TASK-009b (saved addresses, L3), branch `feat/task-009b-saved-addresses`, draft #71. Approved by the maintainer (2026-12-01: "Approve, migration OK"); criteria in the [v0.4 execution plan](plans/v0.4-execution.md) step 8. Local Codex adversarial rounds 1–3 done, 6 findings fixed (address text in the default name, Profile list scroll, list/save races, failed list read), each with a test that fails without its fix; triage on the PR. Cloud Codex asked on `0130994`. Three rounds reached: one more round is the maintainer's call. **Not done:** migration not applied to the hosted database; live check in the emulator.
- **Also open (asked by the maintainer at resume, 2026-12-01):**
  - **#72 `fix/ui-polish` (L1), ready for review:** round back arrow with the craving as the pick's title; "Searching · Near you"; drifting cards fade at the top; Saved sort menu and search icon aligned. CI and cloud Codex clean on `ab6f1ee`; checked in the emulator. Needs "merge".
  - **#73 `feat/distance-50km` (L3), draft:** search distance up to 30 mi / 50 km (decided: "Up to 30 mi / 50 km"). Migration `20261202110000` widens the `profiles` check; `places-search` `MAX_RADIUS_M` 50000; slider stops 0.5–30 mi with end labels. Local Codex: 1 medium (release order) handled by the order in the PR body, which needs his agreement; cloud Codex clean on `5f8a78d`. Release order: `db push` after #71's migration, then merge (redeploys `places-search`), then a live 30 mi check.
- **Last verified (PC, 2026-12-01 ~9 pm PST):** #71 `flutter analyze` clean, `flutter test` 431 passed. #73: `flutter test` 421, `node --test` 278 passed / 1 skipped, `supabase test db` 99 passed (local stack, migration applied cleanly). #72: `flutter test` 421.
- **State:** hosted functions: `places-search` v66, `saved-places` v17, `place-details` v29 (all `main`). The maintainer's profile stores `distance_unit = miles` and 12 mi.
- **Open problems (the maintainer's):**
  - **TASK-012, draft #64:** behind `main` (merge from `main`, then reviews and CI again); `thai-patio` INCONCLUSIVE is his call.
  - Accepted residuals: profile saves and named saved places after a lost answer (BACKLOG "Data integrity").
  - Unverified, seen once on the emulator: after system text went 2x → 1x, Home lost "Near you" and the open card.
  - Undecided: where "search anywhere" and "deeper understanding" ([BACKLOG](BACKLOG.md)) go; deleting the remote branch `feat/address-suggestions`; `C:\Developer\Cravera-wt51` on the PC is locked.
- **Notes:** UI work stays on the current model, not Fable (maintainer). On the PC the Supabase CLI runs as `npx -y supabase@3.5.0`; the local stack needs Docker Desktop. Edit scripts on the PC: write them with Write (heredocs drop backslashes). Mac: Supabase CLI via Homebrew; Node 22 needs `--experimental-strip-types`; local reviews run `codex exec -s read-only`.
- **Next action:** on the maintainer's word: a 4th local round on #71 (or not), then `npx -y supabase@3.5.0 db push --remote` (dry run first) for #71's migration, a live check of Save and the chips, and "merge" for #71, #72, then #73 in its release order.
