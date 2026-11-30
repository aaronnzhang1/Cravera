# Handoff

## TASK-UI-5 part 2 · three stacked PRs (release v0.4.0)

- **Order (maintainer, 2026-11-29):** step 3 (TASK-UI-5 part 2) → step 2 rate limits → TASK-009a address suggestions → TASK-007 → 008 → 010 → 011 → location privacy grid → TASK-009b saved addresses → release gates. Criteria: [v0.4 execution plan](plans/v0.4-execution.md).
- **Active:** step 3 as three draft PRs, each stacked on the one before: PR A `feat/ui-5-chat` (L3, the nothing-fits chat), PR B `feat/ui-5-screens` (L2: nav icons, swipe feedback, guest Back, empty field after New craving, "New craving" in reach, summaries whole, shared dialog and sheet look), PR C `feat/ui-5-place` (L2: the matched address for a typed place). Approved mockups: https://claude.ai/artifact/TzdA1TcehJYoPXy8qp3UCd
- **Reviews:** PR A: local Codex adversarial rounds 1–9 (every finding fixed with a test or dropped by the reviewer; rounds 8 and 9 approved), cloud Codex asked for on its final head. PRs B and C: none yet; each is reviewed once it sits on `main` (retargeting voids reviews).
- **Last verified (2026-11-29):** on `feat/ui-5-place`: `flutter analyze` clean, `flutter test` 333 passed. In the app on `Pixel_10_Pro` (guest, San Francisco, live data), PR A only: "Greenlandic seal stew" → "This search didn't find an open match for …" with three suggestion cards; "Something similar" → one more bubble, one refine, same thread. PR B's build is installed on the emulator but not walked; PR C has not been run in the app.
- **State:** app only. No server change, no migration, no new paid call. `places-search` v50 = `main` (not re-checked this session).
- **Open problems:**
  - The closest-places list has not been seen with live data (no craving tried made the server answer `matched: false` with places); PR A's first three criteria stay unticked until it is.
  - Still to do in the app for all three PRs: the walk as guest and signed in, at 1x and 2x text, with screenshots. Signed-in checks use the maintainer's own account (their instruction; the password is never written down).
  - **Decision waiting on the maintainer:** where "search anywhere", deeper understanding and the better take ([BACKLOG](BACKLOG.md), maintainer feedback) go in the order. Each needs a plan first; the first two change the server's search rules (L3).
  - The folder `C:\Developer\Cravera-wt51` is locked by a process; delete it when free. iPhone checks and release gates: [BACKLOG.md](BACKLOG.md).
- **Step 2 notes for later (found 2026-11-29):** `consume_quota` must sit in `public` to be reachable, and BACKLOG says calling a function with revoked execute crashes local Postgres, so its denial should be a role check inside a `security invoker` function plus table grants, proven locally first. The migration and any secret must be live before the merge (a merge redeploys the functions in about 30 s). Count Google calls, not requests (`saved-places` makes up to 50).
- **Next action:** read cloud Codex's result on PR A; then the walk in the app; after the maintainer merges PR A, retarget and review PR B, then PR C.
