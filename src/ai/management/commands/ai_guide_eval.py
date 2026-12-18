import json
from pathlib import Path

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError

from ai import guide_evals, model_api


class Command(BaseCommand):
    """Run the guide's eval on real models: cents a case; needs the AI Gateway."""

    help = "Run the guide's eval (his whole flow, the check tapped) and print what passed (ai/guide_evals.py)."

    def add_arguments(self, parser):
        """Take a case filter, how many times, the test user and the output files."""
        parser.add_argument("--case", action="append", default=[], help="Only cases whose name has this; repeat for more.")
        parser.add_argument("--repeat", type=int, default=1, help="Run every case this many times.")
        parser.add_argument("--model", help="The tool model's id. Default: AI_MODEL.")
        parser.add_argument("--fast-voice", action="store_true", help="Say one word instead of calling the voice.")
        parser.add_argument("--user", default="claude", help="The test user the cases run as.")
        parser.add_argument("--out", help="Write every case's turns to this JSON file.")
        parser.add_argument("--transcript", help="Write every case as readable text to this file.")

    def handle(self, *args, **options):
        """Run each case, as many times as asked, then sum up."""
        if not (settings.AI_GATEWAY_URL and settings.AI_GATEWAY_TOKEN):
            message = "Set AI_GATEWAY_URL and AI_GATEWAY_TOKEN first."
            raise CommandError(message)
        model_api.LABEL["run"] = "eval"
        user = get_user_model().objects.filter(username=options["user"]).first()
        if user is None:
            message = f"No user named {options['user']}."
            raise CommandError(message)
        cases = [case for case in guide_evals.CASES if not options["case"] or any(part in case.name for part in options["case"])]
        results, text = [], []
        for number in range(1, options["repeat"] + 1):
            self.stdout.write(f"\nRun {number}")
            for case in cases:
                result = guide_evals.run_case(case, user=user, model=options["model"], fast_voice=options["fast_voice"])
                results.append((number, result))
                self.stdout.write(self.line(result))
                self.stdout.flush()
                text += [f"[run {number}]", *guide_evals.transcript_of(result), ""]
        self.summary(results, options["repeat"])
        if options["transcript"]:
            Path(options["transcript"]).write_text("\n".join(text))
        if options["out"]:
            with Path(options["out"]).open("w") as file:
                json.dump([self.saved(number, result) for number, result in results], file, indent=1, default=str, ensure_ascii=False)

    def line(self, result):
        """Return one case's result on one line, and what went wrong under it."""
        mark = "pass" if not result.problems else "FAIL"
        voice_requests = result.requests[settings.AI_VOICE_MODEL]
        line = f"  {mark}  {result.case.name}  {result.seconds:.1f}s  ${result.cost:.4f}  voice x{voice_requests}"
        for problem in result.problems:
            line += f"\n        {problem}"
        if result.problems:
            line += f"\n        said: {' | '.join(step.turn['line'] for step in result.played if step.turn)}"[:400]
        return line

    def summary(self, results, repeat):
        """Print how many cases passed each run, and the cases that failed in any."""
        self.stdout.write("\nScores")
        for number in range(1, repeat + 1):
            mine = [result for run, result in results if run == number and not result.case.read]
            passed = sum(not result.problems for result in mine)
            cost = sum(result.cost for run, result in results if run == number)
            self.stdout.write(f"  run {number}: {passed}/{len(mine)} passed, ${cost:.3f}")
        failed = sorted({result.case.name for _, result in results if result.problems and not result.case.read})
        self.stdout.write(f"  failed at least once: {', '.join(failed) or 'none'}")
        self.stdout.write("\nHis lines")
        for line in guide_evals.voice_summary([result for _, result in results]):
            self.stdout.write(f"  {line.strip()}" if line.startswith("his") else f"    {line.strip()}")
        for line in guide_evals.requests_summary([result for _, result in results]):
            self.stdout.write(f"  {line}")

    def saved(self, number, result):
        """Return one result as JSON for the turns file."""
        return {
            "run": number,
            "case": result.case.name,
            "problems": result.problems,
            "cost": result.cost,
            "seconds": round(result.seconds, 1),
            "spend": {purpose: dict(row) for purpose, row in result.spend.items()},
            "steps": [
                {
                    "step": step.step,
                    "line": step.turn["line"] if step.turn else None,
                    "state": step.turn["state"] if step.turn else None,
                    "view": step.turn["view"] if step.turn else None,
                    "replies": step.turn["replies"] if step.turn else None,
                    "steered": step.steered,
                    "seconds": round(step.seconds, 2),
                    "trace": step.trace,
                    "error": step.error,
                }
                for step in result.played
            ],
        }
