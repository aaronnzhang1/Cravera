# Handoff

## v0.4 rework · step 2 next (release v0.4.0)

- **Plan:** [v0.4 execution plan](plans/v0.4-execution.md) (#55): order by risk, each step's risks, proof and maintainer decisions.
- **Done 2026-11-29/30:** #51 search rework, #52 spec, #54 health check, **#53 TASK-UI-5 part 1** (Home, units, pick card, card hours) merged (908deb8). #53 went to L3 (it shows new Google data): local Codex standard rounds 1–2 and adversarial rounds 1–18, every finding fixed with a test; round 18 approved and cloud Codex clean on 0bb8c3e.
- **Card hours:** from Google only, worked out on the server with the place's time zone (`closesAt`, `closesLocal`, `hoursDate`, `dayEndsAt`, today's line only in a shift that began today). The app judges them by the server's clock (`serverTime` plus a stopwatch; the cautious clock for expiry, the earliest one for "Closes soon"); without `serverTime` it shows no hours. Later-date closings name the weekday.
- **Live:** `places-search` v50 = `main` (auto-deployed by #53's merge; checked by download). Merging any PR to `main` redeploys the functions from `main`.
- **Last verified (2026-11-30):** `main` at 908deb8: function tests 204, `flutter test` 300, `flutter analyze` clean. In the app on `Pixel_10_Pro` (guest, San Francisco), a card read "Open until 8 PM. Today: 11:30 AM – 2:30 PM, 4:00 – 8:00 PM".
- **Decisions (maintainer, 2026-11-29):** quotas stay at 250/day and Gemini on the free tier while only the maintainer tests (the real key was never committed); both are release gates.
- **Open problems:** guest "old UI": on `main` the guest Home is the new design; still to learn which screen looked old (step 3 covers the other screens). The folder `C:\Developer\Cravera-wt51` is locked by a process; delete it when free. iPhone checks and release gates: [BACKLOG.md](BACKLOG.md).
- **Next action:** step 2, rate limits and daily ceilings (L3, a migration). Needs the maintainer's OK on the limits (proposed: 30 searches per 10 minutes per device, a daily ceiling per function below the Google quota) and on the migration.
