# Handoff

## v0.4 rework · TASK-UI-5 in progress (release v0.4.0)

- **Active:**
  - **TASK-UI-5 part 1** (#53, branch `feat/ui-5-home`, L3 since it shows new Google data; plan in #55): Home, miles/km from the phone's region, pick card part 1 ("Not this" / "Let's go", haptics, swipe) and **card hours** done: "Open until 10 PM", "Closes soon · 9:40 PM" under 45 min, Google's line for today, in the place's own time. `places-search` asks Google for `nextCloseTime`, `weekdayDescriptions` and `utcOffsetMinutes` (Text Search Enterprise, the tier it already bills for rating and price; checked on Google's data-fields page 2026-11-29). **Next:** the nothing-fits chat, the nav bar, the every-screen pass (items in [BACKLOG.md](BACKLOG.md)); then local Codex and cloud Codex.
  - **Guest "old UI"** (maintainer, 2026-11-29): on #53 the guest Home is the new design (checked in the app). Still to learn which screen looked old; the likely answer is a build from `main`, or Saved/Friends/Profile/sign-in, which the every-screen pass covers.
- **Merged 2026-11-29:** #52 v0.4 spec (4bb7036), #54 health check (ff7a27a), #51 TASK-006 search rework (b456ab8). #51 went through local Codex adversarial rounds 7–17 this session: 10 findings, all fixed with tests, round 17 approved and cloud Codex clean on 5350482. Two residual risks are in BACKLOG.md.
- **Live:** `places-search` v41, deployed by hand from #53 at 0fc4346 (card hours). Merging any PR to `main` redeploys `main`'s functions (v40 came from #51's merge), so v41 lasts until the next merge. Merge #53 to make it permanent.
- **Last verified (2026-11-29):** #53 at 0fc4346: function tests 193 (places-search 147), `flutter test` 276, `flutter analyze` clean. Live v41: a ramen search in San Francisco returned `closesAt`/`hoursToday` for every result. In the app on `Pixel_10_Pro` (guest, San Francisco), the HINODEYA card shows "Open until 10 PM · Today 11:00 AM – 10:00 PM".
- **State:** `main` has the TASK-006 search (understand + judge over Google's reviews, golden set, relative Cheaper/Closer, honest wording when nothing fits) and the v0.4 spec. TASK-004 (Saved hub) and TASK-UI-4 (smart card) are done on Android.
- **Open problems:** iPhone checks and release gates are in [BACKLOG.md](BACKLOG.md). Google quotas are 250/day for testing (maintainer, 2026-11-29). The folder `C:\Developer\Cravera-wt51` (an old worktree) is locked by a process; delete it when free, then run `git worktree prune`.
- **Next action:** the nothing-fits chat on #53.
