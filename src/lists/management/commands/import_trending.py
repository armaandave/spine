import json
import sys
from datetime import date
from pathlib import Path

from django.core.management.base import BaseCommand, CommandError

from lists import trending


class Command(BaseCommand):
    help = (
        "Store one day's Trending lists from scripts/trending/run.py: "
        '{"day": "2026-12-02", "lists": {"all": [...], "movie": [...]}}.'
    )

    def add_arguments(self, parser):
        parser.add_argument("path", help="The day's JSON file, or - to read it from stdin")

    def handle(self, *args, **options):  # noqa: ARG002
        text = sys.stdin.read() if options["path"] == "-" else Path(options["path"]).read_text()
        try:
            payload = json.loads(text)
            date.fromisoformat(payload["day"])
        except (ValueError, KeyError, TypeError) as error:
            raise CommandError(f"Not a day of Trending lists: {error!r}") from error
        for list_key, words in trending.import_day(payload).items():
            self.stdout.write(f"{list_key}: {words}")
