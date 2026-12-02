# Backlog

Open follow-ups, release gates and known platform facts. Not loaded every session: read it when a task touches one of these areas. Add an item when a review finding is deferred; remove it in the change that fixes it. The full history of each item is in Git (`docs/CURRENT.md` before 2026-11-29's trim).

## Release gates (before any build leaves the maintainer)

- Location sheet: when the daily `places.pick` / `places.getPlace` limit is reached, picking a suggestion says "Couldn't find that place. Try a fuller address…" instead of the limit (seen live 2026-12-01). Fix: pass the 429 through and say Cravera's daily limit is reached.
- **Rate limits:** live since v0.4 step 2 ([ADR 0007](adr/0007-rate-limits.md), #59; the live proof is in its last comments). Before release: lower the ceilings with the Google quotas below; check the Gemini ceiling (1,000 a day) against Gemini's own quota; a per-caller daily limit (one caller can use up a day's ceiling); the two accepted risks in ADR 0007 if they start to matter.
- **Google quotas:** SearchText, GetPlace and GetPhotoMedia have daily quotas. The maintainer raised them to 250/day for testing (2026-11-29); about 30/day keeps the Enterprise SKUs inside the free 1,000 a month. Lower them before release.
- **Gemini paid tier** (ADR 0005), **the very last step**: stays free until the whole app is done and the maintainer decides how to market it (maintainer, 2026-12-01). The free tier lets Google use what's sent (craving, candidate names, review text). Switch, then verify the deployed functions use it.
- **Email:** Supabase's built-in mailer only sends to team addresses. Set up custom SMTP (or a Send Email hook), then test sign-up → confirm → sign-in with a non-team address. The confirmation link ends at `http://localhost:3000`: use an app deep link or a static "You're confirmed" page.
- **Saved writes from older builds** (TASK-011 part 1, local Codex round 1, deferred 2026-12-01): the direct `update` grant on `saved_places` lets a build from before the revision column write without one, overwriting a newer note or moving a rated place back without asking (the rating is then cleared). Harmless while only the maintainer's builds exist. Fix before release: writes through an RPC that requires the row id and revision, and revoke the direct `update` grant; a test that a write without them is refused.
- **Android build:** `share_plus` 13.3.1 wants Android Gradle Plugin ≥ 8.12.1; the app pins 8.11.1. Bump it (and check the Gradle wrapper) in its own change before a release build.

## iPhone (needs the Mac)

- iOS Maps key file, then: TASK-004's last criterion (Saved on iPhone), TASK-UI-4 item 4, and the v0.1.0 re-check (craving → open place, No/refine incl. Cheaper, Yes → directions). Then the maintainer tags v0.1.0.
- `ios/Runner/Info.plist` allows landscape on iPhone: check whether intended.

## Search

- Golden run 2026-11-29: pizza, dim sum and Korean BBQ came back without a `fit` (judge skipped or timed out). Check the `places-search` logs in the Supabase dashboard.
- When Gemini fails on a refine, the fallback (`logic.ts` `fallbackText`) can keep a landmark the guest replaced (PR #32, round 4).
- Only Google's first page (20 places) is fetched.
- Accepted with the location privacy grid (#70, 2026-12-01, local Codex round 4): Closer asks Google for the guest's whole radius (a smaller area would follow the exact distance to the shown place), so in a dense area the one page of 20 can all be farther than the card and the app says "nothing closer" while a nearer match lies beyond the page. Fix if it matters: a bounded second page from snapped inputs only.
- Accepted residuals: a priced search Google answers empty costs 2 Places calls (until the rate-limit gate); an old `places-search` with a new app can search twice (#49); Cravera's take can paraphrase past the word checks (ADR 0005).
- Accepted in #51 (2026-11-29, adversarial rounds 7–17): a modified client claiming an understood intent can make at most 2 Places calls per request (fix: sign server-issued intents; a maintainer decision); Cheaper from $$ or more uses Google's paid-level price filter, so Free places can't turn up.
- Smart card, seen in the app 2026-12-01: the checked fact "Rated 4.4 on Google" repeats the rating chip just above it; on one place (House of Thai 2) "What it is" in Cravera's take repeated the first line of "What people say" word for word. Both are server text (ADR 0005).
- `docs/plans/search-rework.md` is on `main` since #51: move its lasting decisions to an ADR, then delete it.

## Maintainer feedback, 2026-11-29 (needs a plan before building)

- **Search anywhere.** "smashburgers in LA" from San Francisco finds nothing: the search is a hard box around the location chip (`logic.ts`, `locationRestriction`) and the intent prompt drops a named city (`gemini.ts`). The maintainer wants to browse places in another area from home. Checked live: plain "smashburgers" returns 20 places in San Francisco, so only the named area fails.
- **Deeper understanding.** The maintainer wants Cravera to read a craving "like a waiter" (what was meant, not only what was said), beyond simple prompts, and to browse several places, including ones seen on TikTok. Cravera has no TikTok data and restaurant facts stay Google's, so "seen on TikTok" can only mean searching a place by name.
- **Cravera's take is too generic** (TASK-008, built on `feat/task-008-take-advisor`; on 2026-11-30 the cards seen in the app carried Gemini's take, not the template). Both picks seen in the app on 2026-11-29 showed the template sentence ("Here's a … restaurant where you can eat in…"), which is the fallback when the AI take fails or is rejected: find out why first (function logs). Wanted: an answer to the craving, for example that reviewers mention the mango sticky rice asked for, still only from that place's Google data (ADR 0005).

## Data integrity

- `profiles` (#35, round 3; since TASK-010 also the distance unit): a save whose answer is lost can be overtaken by an older write. Fix: a revision column with conditional updates, as `saved_places` has since TASK-011 part 1.
- `saved_addresses` (#71, local Codex round 2): retrying a named place after its save answer was lost can store it twice (the list is read again, so both show and either can be removed; at most 10). Fix: a per-attempt request ID the insert is unique on.
- Friends (TASK-015 F1, local Codex round 3; deferred by the maintainer, 2026-12-02): `list_friends` answers at most the API's row cap (1,000), so past that many friends and requests some rows are silently missing. Fix: page by (time, ID) with a "Show more". Nobody is near it.
- Delete account: a lost answer plus an expired token stays "unknown" until Delete is retried or the app restarts (#30, round 3). Fix: remember an unconfirmed delete and reconcile on launch.
- Sign-in and sign-up: leaving the form while a request is pending (phone Back, the guest's Back button, the "Sign up" / "Sign in" link) does not cancel it, so a late answer still signs that account in, and a reopened form can send a second request (#57, round 14; on `main` only the link did this, since phone Back closed the app; deferred by the maintainer, 2026-11-29). Fix in the session layer: drop an abandoned attempt and add a request timeout. Auth code, so L3.

## App and UI (TASK-UI-5 part 2; each item's PR or reason is in [the plan](plans/v0.4-execution.md), step 3)

- The card body can wait ~9 s on Cravera's take: show the details first. Both arrive in one server answer, so it needs a second request per card (or a cache): a cost decision for the maintainer. Not done in TASK-008, whose two notes may make the wait a little longer (watch it in the live check).
- Very fast tab taps can make a page jump sides as it leaves (#22, round 4).
- Keyboard: Tab forward does not scroll a page up to a link that is above the view (Flutter reveals downward on Tab, upward on Shift+Tab), so focus can land out of sight on the scrolled card (#57).
- Place suggestions (#61, adversarial round 13): going back to words already asked for in the same opening of the sheet sends Google the same request again (one more of the sheet's twelve). Fix: remember answers by words for the life of the session token. Bounded by the sheet's cap and the daily ceiling, so not built yet.
- Unverified: some first picks showed the placeholder instead of a photo (Berkeley ramen, Perbacco). Watch for it during live checks; chasing it costs paid photo calls.
- "kangaroo steak" (San Francisco) makes the live server answer `matched: false` with places: use it to see the closest-places chat. The places it lists (bars, a sandwich chain) show how weak "closest" is today: part of the search work below.

## Platform facts

- Local Postgres (supabase/postgres 17.6.1.111): calling a function whose execute is revoked crashes the server inside `supautils`. Tests use `has_function_privilege` instead; never try it on the hosted project.
- If sign-up returns 500, check Logs → Auth first (once it was Auth's own migrations; a project restart fixed it).
- The Supabase logs CLI doesn't work for counting calls; use the Google Cloud console's API metrics.
- The `secrets` check reads every commit on a branch, so a made-up value that looks like a secret (for example a UUID in a variable named `token`) fails it for good: use plainly fake values such as `00000000-0000-4000-8000-000000000001` (seen on #60, 2026-11-29; the branch was rebuilt as `feat/place-suggestions`).
- Cloud Codex can leave P2 findings as inline review comments while its summary comment still says "Didn't find any major issues": read `gh api repos/<owner>/<repo>/pulls/<n>/comments` as well, and reply to and resolve each thread (the `main` ruleset wants them resolved). Missed for a while on #61.
- Edge Function tests run locally, not in CI: `node --test supabase/functions/<name>/*.test.ts` (Node 24 on the PC; Node 22 on the Mac needs `--experimental-strip-types`).
- Web builds ignore `followRedirects = false`; web isn't a target.
- PC: `adb` and `emulator` live under `%LOCALAPPDATA%\Android\Sdk` (not on PATH); in Git Bash set `MSYS_NO_PATHCONV=1` for `adb shell` paths. Supabase CLI at `~/bin/supabase.exe`.
- Merging any PR to `main` redeploys the Edge Functions from `main` (the Supabase GitHub integration: #52's merge at 23:25:59 UTC made `places-search` v38 from `main` 30 s later, undoing a hand deploy from a branch). A hand deploy from an unmerged branch lasts only until the next merge.
- Branch `feat/usage-limit-handover` is kept on purpose (closed PR, maintainer 2026-11-27).
