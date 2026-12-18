#!/usr/bin/env python3
"""Spine's daily Trending: ask Claude for the hits of the moment, then import them.

launchd runs this on HomeMac each morning (com.armaan.spine-trending; install.sh). It makes
nine `claude -p` runs on Armaan's Claude subscription, three at a time, each searching the
web: every media type ranked together ("all", 20 picks) and each type on its own (10). The
answers go to `manage.py import_trending`, which matches them to Spine's catalog
(src/lists/trending.py), in production and on the test backend that Spine Dev talks to.

Usage: scripts/trending/run.py [--to production,test-backend] [--checkout PATH]
  --to        where to import (default: both)
  --checkout  import into that checkout's own dev database instead (never the main checkout's)

Everything a run asked and got is kept in ~/.local/state/spine-trending/<day>/: each list's
full log (<list>.jsonl: every search and what came back) and answer (<list>.json),
payload.json (what was imported) and run.log. A long-lived login made with
`claude setup-token` is read from ~/.config/spine-trending/claude-token when that file exists;
otherwise `claude` uses its normal login. Runs on the system Python (3.9): standard library only.
"""

import argparse
import json
import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime
from pathlib import Path

HOME = Path.home()
REPO = Path(__file__).resolve().parents[2]
STATE = HOME / ".local/state/spine-trending"
TOKEN_FILE = HOME / ".config/spine-trending/claude-token"
CLAUDE = HOME / ".local/bin/claude"
DOCKER = "/usr/local/bin/docker"
CONTAINER = "spine"
RUN_SECONDS = 1200
IMPORT_SECONDS = 1800

# key: (what to ask for, what people do with it, how many)
LISTS = {
    "all": (
        "movies, TV shows, video games, books, albums, anime, manga and comics",
        "watching, playing, reading, listening to",
        20,
    ),
    "movie": ("movies", "watching", 10),
    "tv": ("TV shows", "watching", 10),
    "game": ("video games", "playing", 10),
    "book": ("books", "reading", 10),
    "music": ("albums", "listening to", 10),
    "anime": ("anime series", "watching", 10),
    "manga": ("manga series", "reading", 10),
    "comic": ("comics and graphic novels (not manga)", "reading", 10),
}
TYPES = ["movie", "tv", "game", "book", "album", "anime", "manga", "comic"]

PROMPT = (
    "Today is {today}.\n\n"
    "What are the {count} biggest {kind} in the world this week, the ones people are {verb} "
    "and talking about right now? Rank them{rank_together} by how big each one is this week, not by "
    "totals built up since it came out. Search the web to find out. Count the hits of the moment, "
    "not evergreen titles that are always this big.{links}"
)
LINKS = {
    "all": " Give each anime's and manga's MyAnimeList page.",
    "anime": " Give each one's MyAnimeList page.",
    "manga": " Give each one's MyAnimeList page.",
}
RULES = (
    "Research with the WebSearch tool only. Use mode \"extended\" for each search, since this "
    "week's news is too new for standard. Use at most {searches} searches. Then give your answer "
    "as the structured output, nothing else."
)


def schema(key):
    pick = {
        "rank": {"type": "integer"},
        "title": {
            "type": "string",
            "description": (
                "Its title alone, with no notes in brackets: a TV show, manga or comic series by its series title, "
                "with no season or volume; an anime by the title of this season's MyAnimeList page"
            ),
        },
        "year": {
            "type": "integer",
            "description": (
                "The year it first came out: a TV show's first season, a book's first edition, a manga or comic "
                "series' first volume, an anime season's own start"
            ),
        },
        "creator": {"type": "string", "description": "The author or artist for a book, album, manga or comic; otherwise empty"},
        "link": {"type": "string", "description": "For anime and manga, its MyAnimeList page; otherwise empty"},
        "why": {"type": "string", "description": "A few words, with a number if you have one"},
    }
    required = ["rank", "title", "year", "why"]
    if key == "all":
        pick["type"] = {"type": "string", "enum": TYPES}
        required.append("type")
    picks = {"type": "array", "items": {"type": "object", "properties": pick, "required": required}}
    return {"type": "object", "properties": {"picks": picks}, "required": ["picks"]}


def prompt(key, today):
    kind, verb, count = LISTS[key]
    together = " against each other in one list," if key == "all" else ""
    return PROMPT.format(
        today=f"{today:%A}, {today:%B} {today.day}, {today.year}",
        count=count,
        kind=kind,
        verb=verb,
        rank_together=together,
        links=LINKS.get(key, ""),
    )


class Run:
    def __init__(self, day):
        self.day = day
        self.folder = STATE / day.isoformat()
        self.folder.mkdir(parents=True, exist_ok=True)
        self.log_file = self.folder / "run.log"

    def log(self, message):
        line = f"{datetime.now():%H:%M:%S} {message}"
        print(line, flush=True)
        with self.log_file.open("a") as log:
            log.write(line + "\n")

    def ask(self, key, env):
        """Return one list's picks, or None when both tries failed."""
        searches = 12 if key == "all" else 8
        command = [
            str(CLAUDE), "-p",
            "--model", "opus",
            "--tools", "WebSearch",
            "--allowedTools", "WebSearch",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--no-session-persistence",
            "--output-format", "stream-json", "--verbose",
            "--json-schema", json.dumps(schema(key)),
            "--append-system-prompt", RULES.format(searches=searches),
            prompt(key, self.day),
        ]
        for attempt in (1, 2):
            try:
                done = subprocess.run(
                    command, capture_output=True, text=True, timeout=RUN_SECONDS, env=env, cwd=self.folder, check=False,
                )
            except subprocess.TimeoutExpired:
                self.log(f"{key}: try {attempt} took over {RUN_SECONDS // 60} minutes")
                continue
            (self.folder / f"{key}.jsonl").write_text(done.stdout)
            answer = final_answer(done.stdout)
            if answer is None:
                self.log(f"{key}: try {attempt} exit {done.returncode}: {done.stderr.strip()[:300]}")
                continue
            (self.folder / f"{key}.json").write_text(json.dumps(answer))
            picks = (answer.get("structured_output") or {}).get("picks")
            if picks and not answer.get("is_error"):
                self.log(f"{key}: {len(picks)} picks, {answer.get('num_turns')} turns, {answer.get('duration_ms', 0) // 1000}s")
                return picks
            self.log(f"{key}: try {attempt} gave no picks: {str(answer.get('result'))[:300]}")
        return None

    def import_to(self, target, payload, env):
        """Run import_trending on one target; return whether it worked."""
        stdin, cwd = None, None
        if target == "production":
            command = [DOCKER, "exec", "-i", CONTAINER, "python", "manage.py", "import_trending", "-"]
            stdin = payload.read_text()
        elif target == "test-backend":
            command = ["bash", str(REPO / "scripts/ios/test-backend.sh"), "import-trending", str(payload)]
        else:  # a checkout: its own SQLite database, and Redis DB 5 under its own prefix
            command = ["uv", "run", "--locked", "python", "manage.py", "import_trending", str(payload)]
            cwd = Path(target) / "src"
            redis = "redis://localhost:6379/5"
            env = dict(env, REDIS_URL=redis, CELERY_REDIS_URL=redis, REDIS_PREFIX=f"local-{Path(target).name}:")
        try:
            done = subprocess.run(
                command,
                input=stdin,
                capture_output=True,
                text=True,
                timeout=IMPORT_SECONDS,
                cwd=cwd,
                env=env,
                check=False,
            )
        except (subprocess.TimeoutExpired, OSError) as error:
            self.log(f"import into {target} failed: {error}")
            return False
        output = [line for line in done.stdout.splitlines() if line.split(":")[0] in LISTS]
        self.log(f"import into {target}: " + ("; ".join(output) if output else f"exit {done.returncode}"))
        if done.returncode:
            self.log(done.stderr.strip()[-1500:])
        return done.returncode == 0


def final_answer(stream):
    """The answer at the end of a run's stream-json log (its "result" event), or None."""
    for line in reversed(stream.splitlines()):
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict) and event.get("type") == "result":
            return event
    return None


def base_env():
    return dict(os.environ, PATH=f"{HOME}/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin")


def claude_env():
    """The environment for `claude -p`: the long-lived login when there is one."""
    env = base_env()
    if TOKEN_FILE.exists():
        env["CLAUDE_CODE_OAUTH_TOKEN"] = TOKEN_FILE.read_text().strip()
    return env


def main():
    parser = argparse.ArgumentParser(description="Ask Claude for today's Trending and import it.")
    parser.add_argument("--to", default="production,test-backend", help="production, test-backend or both")
    parser.add_argument("--checkout", help="import into this checkout's dev database instead")
    args = parser.parse_args()
    if args.checkout:
        checkout = Path(args.checkout).resolve()
        if checkout == (HOME / "projects/spine").resolve():
            sys.exit("The main checkout's database holds personal data; use a worktree.")
        targets = [str(checkout)]
    else:
        targets = [target.strip() for target in args.to.split(",") if target.strip()]
        unknown = set(targets) - {"production", "test-backend"}
        if unknown:
            sys.exit(f"Unknown target: {', '.join(sorted(unknown))}")

    run = Run(date.today())
    run.log(f"asking for {len(LISTS)} lists")
    env = claude_env()
    with ThreadPoolExecutor(max_workers=3) as pool:
        answers = dict(zip(LISTS, pool.map(lambda key: run.ask(key, env), LISTS)))
    failed = [key for key, picks in answers.items() if not picks]
    if len(failed) == len(LISTS):
        run.log("no list came back; nothing imported")
        return 1
    payload = run.folder / "payload.json"
    payload.write_text(json.dumps({"day": run.day.isoformat(), "lists": {key: picks for key, picks in answers.items() if picks}}, indent=1))
    imported = [run.import_to(target, payload, base_env()) for target in targets]
    if failed:
        run.log(f"no answer for: {', '.join(failed)} (those lists keep their last day)")
    return 0 if all(imported) and not failed else 1


if __name__ == "__main__":
    sys.exit(main())
