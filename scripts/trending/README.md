# Trending

Home's Trending tile shows the world's biggest titles right now, the same list for everyone. A web search
picks them each morning on HomeMac, with Claude on Armaan's subscription.

## How it works

1. At 6:00, launchd runs `run.py` (job `com.armaan.spine-trending`, from the main checkout). It makes nine
   `claude -p` runs with Opus and web search, three at a time: every media type ranked together (`all`,
   20 picks) and each type on its own (10 picks). Each run takes about a minute.
2. The answers go to `manage.py import_trending` in production (`docker exec spine`) and on the test
   backend Spine Dev talks to (`scripts/ios/test-backend.sh import-trending`).
3. The import (`src/lists/trending.py`) matches each pick to the catalog with the featured lists' title
   search, by title, year and type. An anime or manga pick with a MyAnimeList link is matched by the link
   when the linked title agrees with the pick. A pick that matches nothing is dropped. A list that matches
   fewer than 3 picks keeps its last day, and days older than 30 are removed.
4. `GET /api/v1/trending/` gives each viewer up to 10 titles: the `all` list without the types they turned
   off, filled from their types' own lists. Home shows it, subtitled "Worldwide". Without a list (an older
   server, or before the first day), Home's Trending is what friends logged, as before.

Each day's runs are in `~/.local/state/spine-trending/<day>/`: each list's full log (`<list>.jsonl`, every
search and what came back, about 125 KB) and answer (`<list>.json`), `payload.json` and `run.log`.

The question ranks by this week, "not by totals built up since it came out": without that, on a release
week a title four weeks in could rank on its running total above a bigger one opening that day.

## Setup (once, on HomeMac, after the ship)

```sh
claude setup-token                    # a login that lasts a year; copy the token it prints
scripts/trending/install.sh token     # paste it
scripts/trending/install.sh           # the daily job
```

Without a saved token the job uses `claude`'s normal login, which renews itself and can fail.

Run it now: `/usr/bin/python3 -I scripts/trending/run.py`. Re-import a day: `manage.py import_trending
<payload.json>` (in production: `docker exec -i spine python manage.py import_trending - < payload.json`).
Try it on a worktree's own database: `run.py --checkout <worktree>`.
