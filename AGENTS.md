# AGENTS.md

This file gives AI coding agents project-specific operating instructions for this repository.

Status: Advisory v1.
Enforcement: Advisory (not mandatory gate).

---

## 1) Project Intent

`spine` (formerly YamTrack) is a Django-based multi-media tracker.

Current product direction from maintainer:
- Evolve from local/private tracker into a social platform (Letterboxd-style social behaviors) for all media types.

Source product intent reference:
- `spine-prd.md` (early PRD; directionally useful even if some implementation details have advanced).

---

## 4) Non-Negotiable Safety Rules

1. Do not commit or expose secrets from `.env` or settings defaults.
2. Do not remove/disable DB constraints casually, especially around `Item`, status enums, and uniqueness checks.
3. Preserve migration integrity:
   - Schema/model changes require migrations.
   - Never hand-edit old migrations unless explicitly requested.
   - Include migrations for social features and data model changes (prototypes included).
4. Destructive/contract-breaking migrations are not allowed.
5. Preserve async behavior:
   - If changing event, notification, diary, or import flows, validate Celery task triggering still works.
6. Avoid broad refactors unless explicitly requested; prefer minimal, bounded changes.
7. Do not break HTMX partial responses when modifying views/templates.
8. Do not introduce breaking URL changes without explicit migration/redirect plan.

---

## 5) Local Development Commands

Python/package workflow standard:
- Use `uv` with `uv.lock` for Python dependencies: the same set CI and the production image install. `uv run --locked <command>` keeps each checkout's or worktree's `.venv` in sync and runs the command.
- Use `npm` for frontend/Tailwind.

Recommended:
- `./start-dev.sh` (starts Tailwind watcher + Django dev server on `127.0.0.1:8001`)

Manual:
- `npm run build-css` (watch mode)
- `cd src && uv run --locked python manage.py runserver 127.0.0.1:8001` (8000 is production on the server Mac; see section 16)

Background services (when needed):
- Redis
- `cd src && CELERY_REDIS_URL=redis://localhost:6379/5 REDIS_PREFIX=<checkout>: uv run --locked celery -A config worker -l info` (never a worker on Redis DB 0; see section 16)
- `cd src && uv run --locked celery -A config beat -l info`

---

## 6) Testing and Validation

Primary checks before handing off non-trivial changes:

1. While building, run only the tests for the area you changed:
   - `cd src && uv run --locked python manage.py test <app_or_test_path>`
   - plus `uv run --locked ruff check src` and, if models changed, `makemigrations --check --dry-run`.
2. The full suite (`scripts/check.sh`: ruff, models without a migration, the suite on SQLite) runs once per feature, inside the ship line (`scripts/ship-merge.sh`, `scripts/ios/SHIP.md`), not after every change. CI runs the suite again on Postgres before anything deploys.
3. For template/HTMX changes, verify:
   - Full-page load
   - Partial fragment response
   - No broken CSRF/HTMX headers
4. For Celery-triggering logic, verify task enqueue paths still execute.

Do not introduce new formatter/linter requirements unless explicitly requested.

---

## 7) Domain Guardrails

### 7.1 Core Tracking Models

Be careful when changing:
- `src/app/models.py`:
  - `Item` uniqueness/check constraints
  - `Media`/`BasicMedia` status and progress semantics
  - TV/Season/Episode relationship logic
  - Diary model behavior and constraints (target product direction: social diary across all media types)

### 7.2 User and Preferences

Be careful when changing:
- `src/users/models.py`:
  - Custom `User` preference fields and validation constraints
  - Enabled media type behavior (impacts UI visibility, search, events, stats)

### 7.3 Calendar and Notifications

Be careful when changing:
- `src/events/calendar.py`, `src/events/models.py`, `src/events/notifications.py`
  - Event generation/update cleanup
  - Sentinel datetime handling and sorting
  - Notification dedupe/exclusions

### 7.4 Integrations

Be careful when changing:
- `src/integrations/`:
  - Import modes (`new` vs `overwrite`)
  - OAuth callback handling
  - Webhook matching logic
  - CSV export field compatibility

---

## 8) Template/Frontend Guardrails

1. Keep existing server-rendered + HTMX architecture unless a task explicitly requests otherwise.
2. For components in `src/templates/app/components/`:
   - Maintain expected `hx-target`/`hx-swap` behavior.
   - Avoid adding JS that duplicates existing HTMX behavior.
3. CSS source of truth:
   - Edit `src/static/css/input.css`
   - `src/static/css/main.css` is build output.

---

## 9) Social Product Defaults (Maintainer Decisions)

These defaults are now agent guidance:

1. Privacy defaults:
   - Public by default for social surfaces.
   - Users can set private accounts.
2. Visibility scope:
   - Profiles, diary, ratings/reviews, lists, and hall of fame are in social scope.
3. Follow model:
   - One-way follow graph.
   - Private accounts require follow approval.
4. Block behavior:
   - Blocked users cannot view blocker profile content or follow.
5. Interactions:
   - Likes and comments on activity: diary logs and each day's progress (`docs/activity-contract.md`, AC-7).
   - Likes and comments on lists, from the list's own page (not on list cards).
   - Replies go one level deep: a reply to a reply joins the same thread (`docs/activity-contract.md`).
6. Moderation/control:
   - Content edit/delete by author and project owner/admin only.
   - No full moderation-role system required yet.
7. Spoilers:
   - Users can mark reviews/log content as spoilers.
8. Rollout scope:
   - Social features should apply to all media types together (not phased by type).
9. Feed scope/order:
   - Activity is diary logs, each day's progress on a title, starting a title, status moves (paused, stopped, picked back up) and a day of titles added to Planning (only for builds that ask), as defined in `docs/activity-contract.md` and read from the Activity calculation (not ratings without a log, marks, or list activity).
   - Newest date first (no algorithmic ranking yet).
10. Social notifications:
    - A notifications page (the Notifications row on your own profile) lists new followers, follow requests, accepted requests, likes on your logs, days of progress and lists, comments on your posts and lists, and replies to your comments (`src/api/services/notifications.py`). Likes on one post share a line. Opening the page marks it seen; what's unseen is that row's number and the app's badge.
    - Each of those also pushes to the person concerned, unless they turned its kind off in Settings › Notifications (Follows, Comments, Likes). A like waits a minute before it pushes, so a quick unlike sends nothing. A report pushes to the project owner (`src/social/push.py`).
    - Pushes need the `APNS_*` key settings on the server and the app's push entitlement (Release builds only: Spine Dev's wildcard profile can't carry it).
11. Performance expectation:
    - Prioritize fast pages and query hygiene; no hard SLA currently defined.
12. Rate limiting:
    - No product-level social action limits required for now unless abuse appears.
13. Audit logging:
    - Log key social actions (follow/unfollow, follow request accept/reject, block/unblock, likes, review/list visibility changes, and privileged deletions).

Implementation preference:
- Keep tracking foundations stable while adding social layers.
- Reuse existing history/signals patterns where sensible.
- Avoid tight coupling between provider ingestion and social graph/feed logic.

---

## 10) Architecture & Delivery Preferences

1. Feature flags:
   - Not mandatory by default.
   - Use feature flags only when explicitly requested or when risk is high.
2. API strategy:
   - Continue server-rendered + HTMX-first delivery.
   - Add dedicated APIs only when a task explicitly needs them.
3. Backward compatibility:
   - Prefer preserving existing URLs and integration behavior.
   - If breaking changes are unavoidable, include explicit migration/redirect notes.
4. Deployment guidance:
   - Docker is supported but optional for contributors.
   - Local dev commands from `LOCAL_SETUP.md` are the primary reference.
5. Documentation precedence:
   - If setup instructions conflict across docs, treat `LOCAL_SETUP.md` as the source of truth.

---

## 11) Change Scope Expectations for Agents

Every non-trivial change should include:

1. What changed
2. Why it changed
3. Risk points
4. Test coverage added/updated (or what remains untested)
5. Any migration/data impact

If uncertain about business behavior, stop and ask instead of assuming.

---

## 12) Remaining Clarification Points (Non-Blocking)

These do not block current implementation but should be finalized later:

1. Long-term deployment platform choice for publicly hosted Spine.

---

## 13) Feature Workflow

Every feature and fix follows this path. Armaan says what he wants; the prompts in quotes start the later steps.

1. **Start.** Armaan never has to ask for a worktree. Before the first edit to any file in this repo, open a new worktree and branch from the latest `origin/myapp-main`, unless this chat already has one for this work: `git fetch origin`, then `git worktree add .claude/worktrees/<name> -b worktree-<name> origin/myapp-main` (or your own worktree tool, with the same place and base). Never edit in the main checkout: ships need it clean. Questions, research and reviews that change nothing need no worktree.
   - Work only in that worktree. It's inside the repo, so the settings find the main checkout's `.env`. Keep API changes additive. Don't merge or push.
2. **Build.** Implement the feature and verify it with the tests for the area you changed (section 6). The full suite waits for the ship.
   - New logic gets a test. A bug fix gets a test that fails before the fix and passes after it.
   - One test per rule, at the layer where the rule lives. Don't repeat the same rule in the API, listing, import and app tests.
   - Layout, styling and wording changes get no new tests: compile, then check on the phone or simulator. Don't assert on-screen text or read source files as text in tests.
   - Tests must pass with no `.env` and no API keys, as in CI.
3. **Try on the phone.** "Test this on my iPhone." Use the `spine-test-on-iphone` skill (`scripts/ios/TEST_ON_IPHONE.md`). It installs **Spine Dev**, the Debug app, which talks to the always-on test backend on the Mac (`scripts/ios/test-backend.sh`), signed in as its dev user. A branch with backend changes is served from the test backend first (`scripts/ios/test-backend.sh use`); never deploy to test. Armaan's real **Spine** app (TestFlight, production, the real account) is never used for testing. Repeat 2–3 until Armaan is happy.
   - Laptop or HomeMac: before a chat's first iOS build, simulator or test run, check `scripts/ios/machine.sh`; if it says `unset`, ask Armaan which machine in the question picker (`AskUserQuestion`, as `scripts/ios/LAPTOP.md` says) and save his answer with `machine.sh set` (every later step reads it). Ships ask first, and wait in the ship line (`scripts/ship-merge.sh`), which ships everyone waiting together with one test run, so several can run at once. The laptop (`scripts/ios/LAPTOP.md`, `spine-ios-on-laptop` skill) skips this Mac's `ios` queue.
   - A chat that runs on the laptop itself (no `~/projects/spine-deploy` there) doesn't ask: it builds in the laptop's own `ios` queue, and `scripts/ship-merge.sh` hands its branch to HomeMac's ship line (`SHIP.md`, "Shipping from a chat on the laptop").
4. **Ship.** "Ship this." Use the `spine-ship` skill (`scripts/ios/SHIP.md`): verify, merge into `myapp-main` in the main checkout, and push. CI then deploys production, and Xcode Cloud makes a TestFlight build if the iOS app changed. Watch both, verify production, then remove the worktree and delete any scratch simulators it left behind.
5. **Roll back.** "Roll back" if a ship broke production (`scripts/ios/SHIP.md`, Workflow B).

## 14) Shipping: Pushing `myapp-main` Goes Live

- Every push to `myapp-main` runs CI (section 15). When CI passes and the push changes what the backend is built from, the "Deploy production" job deploys that exact commit on this Mac: it backs up the database, rebuilds the stack from `~/projects/spine-deploy`, and verifies it. Migrations run as the new container starts.
- If the push changes the iOS app (`ios/Spine/Spine/`, `ios/Spine/Spine.xcodeproj/` or `ios/Spine/Configs/`), Xcode Cloud archives `Spine` and uploads a TestFlight build. Never write a CI skip marker in a commit message: GitHub Actions honors it and would skip CI and the deploy.
- Merge into `myapp-main` only work that is finished, tested, and safe to run in production. Push only when asked ("ship this" counts).
- `myapp-main` can't be force-pushed or deleted (GitHub ruleset). Deploy another branch or an older commit only by hand, on request: `gh workflow run deploy-backend-desk-mac.yml -f branch=<branch> [-f ref=<sha>]`.
- The backend must keep working for installed builds. Additions are safe; removals and renames need expand and contract (`scripts/ios/SHIP.md`).

## 15) CI

- `.github/workflows/ci.yml` runs on every push to any branch, on GitHub-hosted runners (free for this public repo):
  - "Fast checks": ruff and `makemigrations --check`, with `uv.lock`. The SQLite suite isn't repeated in CI: the ship line runs it (`scripts/check.sh`) on the merged commit before pushing.
  - "Database checks (1/3, 2/3, 3/3)": every migration, then the full suite on Postgres 16 like production, split into three parts that run on three machines at once (`scripts/test_shards.py`; `config/tests/test_test_shards.py` checks the parts add up to exactly the full suite). Crash safety is off (tests don't need it).
  - "Deploy production": pushes to `myapp-main` only, after both pass (`deploy-backend-desk-mac.yml`).
- Upstream's App Tests and Stale workflows are disabled in GitHub. Leave upstream's workflow files unedited so upstream merges stay clean.
- When CI goes red, find the run with `gh run list`, read the failure with `gh run view <run-id> --log-failed`, reproduce it (`scripts/check.sh`, or the Database checks commands against a throwaway Postgres), fix the cause, and push. Keep `myapp-main` green.
- Never make a check pass by weakening it: no skipping or deleting a failing test, and no `continue-on-error`. If a check itself is wrong, change it on purpose in its own commit.
- `src/api/tests/test_deploy_workflow.py` pins the deploy workflow and script; change them together.
- The production Mac is a self-hosted runner for this public repo. Workflow runs from fork pull requests wait for Armaan's approval (repo setting); never approve one without reading it. Never send a self-hosted job a `pull_request` or `pull_request_target` event.

## 16) Databases and Production

- Production runs in Docker on this Mac: `spine` (published on `127.0.0.1:8000`; the Cloudflare tunnel serves it as `api.spine-api.com`), `spine-db` (Postgres 16) and `spine-redis`, in Compose project `spine`, built from `~/projects/spine-deploy`. Postgres and Redis aren't published to the host.
- Local development never connects to production's database. Every checkout uses its own SQLite file (`src/db/db.sqlite3`, empty in a new worktree) and the Homebrew Redis on 6379.
- Never point a dev server, build, or script at port 8000: it is production. Only Release builds of the iOS app (Spine, from TestFlight) talk to production. Debug builds are a separate app, Spine Dev (`com.armaan.Spine.dev`), that never does (`ios/AGENTS.md`), so test accounts and test ratings stay out of production's data.
- The always-on test backend (`scripts/ios/test-backend.sh`) is the server Spine Dev talks to: a launchd job (`com.armaan.spine-test-backend`) on port 8010, at low priority, serving `myapp-main` from `.claude/test-backend` with its own SQLite test database (test accounts only). Leave the job and that checkout alone except through the script; shipping runs its `update`.
- Don't run `docker compose` in `~/projects/spine` or a worktree: production's Compose project is also named `spine`. The main checkout's `.env` sets `COMPOSE_PROJECT_NAME=spine-dev` as a guard. Never stop, recreate, or `down` the production containers by hand.
- `.env.production` holds production's secrets. It lives in the main checkout and is symlinked into `~/projects/spine-deploy`, so editing it changes production at the next deploy. Never print or edit it.
- These touch production on purpose; run them only on request: the deploy workflow, `scripts/backup-production.sh`, `scripts/external-ratings-production.sh`, `scripts/music-catalog-production.sh` (the music data move; it backs up first), `scripts/activity-steps-production.sh` (Activity's one-time data steps; it backs up first, and `SHIP.md` says when each runs), `scripts/restore-check.sh` (it reads one user count), `scripts/trending/run.py` (launchd runs it each morning; `--checkout <worktree>` imports into a worktree's own database instead), and the "External Ratings Production Backfill" and "Sync Featured Lists to Production" workflows.
- `python manage.py compare_activity_numbers` writes nothing to the database: counts and user ids only, in a transaction it rolls back. The Stats build it runs may store list sizes in Redis, the same values any Stats page stores. Inside the production container it's a count Armaan has approved, so it can run there when a ship's steps call for it. It compares each number Stats reads with what the Activity list adds up to; they agree by design. Every type reads the calculation (`CALCULATED_TYPES`) since Activity's Phase 3, and the old per-type counters are gone.
- Dev Redis DB 0 and DB 5 both hold old Celery backlogs in the unprefixed `celery` queue. Never run a worker against DB 0. A worker on DB 5 needs its own `REDIS_PREFIX`, which `scripts/ios/local-backend.sh` sets.
- Never copy the main checkout's dev database (it holds personal data) or production's.

## 17) App Store Connect

- Spine's App Store Connect app is "Spine Diary", app ID `6825566855` (bundle ID `com.armaan.Spine`, `K8A623RZVV`). The internal TestFlight group "Me" is `4372d914-22d0-4f90-96dd-27ed38e160aa`, with Armaan as its tester. The external group "Friends" (`b7cb78d9-e8dc-48b5-860c-4116fb7e6bd1`) is for anyone who joins by its public link; each build it gets passes Apple's beta review first (`scripts/ios/SHIP.md`, step 9). Check it with `ASC_APP_ID=6825566855 node ~/.appstoreconnect/asc.mjs status`.
- Xcode Cloud's workflow "Default" (`402D425F-065C-42A4-87AB-E95241728CC8`) archives `Spine` when a push to `myapp-main` touches `ios/Spine/Spine/`, `ios/Spine/Spine.xcodeproj/` or `ios/Spine/Configs/`, and uploads it to TestFlight; "Me" and "Friends" get every build. The app is iPhone-only: an iPad target that supports only some orientations fails Apple's upload check.
- `node ~/.appstoreconnect/asc.mjs` reads Pylon's app by default; `ASC_APP_ID=<id>` points it at another app. `status` and `get` are reads. `post` and `patch` write: ask first, except where `scripts/ios/SHIP.md` says the ship request covers it.
- The tool signs requests with the API key in `~/.appstoreconnect/private_keys/`. Never copy, print, or commit that key.
- Xcode Cloud assigns build numbers when it uploads. Tag the commit behind each TestFlight build, for example `ios-1.0-build3`.

## 18) Spine World (`world/`)

- `world/` is a standalone Vite + three.js web page that shows Armaan's logged titles as posters in three modes: Burst, Orbit and Tunnel. It is separate from the Django app and the iOS app, and its own `world/README.md` covers running it, its data contract and `window.spine` for a web view.
- Its data, about 127 MB of posters plus his `world.json`, is never committed. `world/public/data` is a symlink to `~/projects/spine-world/site-data` on HomeMac.
- Design rule (`world/DESIGN.md`): only posters and edge typography, flat posters, no lines, glows or panels.
