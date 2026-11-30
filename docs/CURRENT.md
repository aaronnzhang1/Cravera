# Handoff

## TASK-UI-5 part 2 · PR A, the nothing-fits chat (release v0.4.0)

- **Order (maintainer, 2026-11-29):** step 3 (TASK-UI-5 part 2) → step 2 rate limits → TASK-009a address suggestions → TASK-007 → 008 → 010 → 011 → location privacy grid → TASK-009b saved addresses → release gates. Details and each step's criteria: [v0.4 execution plan](plans/v0.4-execution.md).
- **Active:** step 3, three PRs. PR A (branch `feat/ui-5-chat`, L3): the chat lists the closest open places when nothing fit, suggestion cards, "this search" wording, one request per refine. Then PR B (nav bar, every-screen pass, L2) and PR C (matched-address stopgap, L2). Mockups the maintainer approved: https://claude.ai/artifact/TzdA1TcehJYoPXy8qp3UCd
- **Last verified (2026-11-29):** `flutter analyze` clean, `flutter test` 310 passed on the branch. In the app on `Pixel_10_Pro` (guest, San Francisco, live data): "Greenlandic seal stew" → "This search didn't find an open match for …" with three suggestion cards; "Something similar" → one more bubble, one refine, same thread.
- **State:** app only. No server change, no migration, no new paid call. `places-search` v50 = `main` (not re-checked this session).
- **Open problems:**
  - The closest-places list has not been seen with live data: no craving tried made the server answer `matched: false` with places (it is covered by widget tests with a fake server). PR A's first three criteria stay unticked until it is seen.
  - Signed-in walk and 2x text in the app are still to do for PR A (the maintainer signs in on the emulator).
  - Which screen the maintainer saw as "old UI" is unconfirmed; the chat is the best guess.
  - The folder `C:\Developer\Cravera-wt51` is locked by a process; delete it when free. iPhone checks and release gates: [BACKLOG.md](BACKLOG.md).
- **Step 2 notes for later (found 2026-11-29):** `consume_quota` must sit in `public` to be reachable, and BACKLOG says calling a function with revoked execute crashes local Postgres, so its denial should be a role check inside a `security invoker` function plus table grants, proven locally first. The migration and any secret must be live before the merge (a merge redeploys the functions in about 30 s). Count Google calls, not requests (`saved-places` makes up to 50).
- **Next action:** PR A's reviews (local Codex standard and adversarial, then cloud Codex), fix findings, then the signed-in and 2x walk in the app.
