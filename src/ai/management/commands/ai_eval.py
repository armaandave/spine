import json
from pathlib import Path

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError

from ai import evals, model_api


class Command(BaseCommand):
    """Run the AI chat's eval on real models: a few cents a run; needs the gateway."""

    help = "Run the AI chat's eval on one or more models and print what passed (ai/evals.py)."

    def add_arguments(self, parser):
        """Take the models, a case filter, the test user and a transcript file."""
        parser.add_argument("--model", action="append", help="A model id; repeat to compare. Default: AI_MODEL.")
        parser.add_argument("--case", action="append", default=[], help="Only cases whose name has this; repeat for more.")
        parser.add_argument("--user", default="claude", help="The test user the cases run as.")
        parser.add_argument("--out", help="Write every case's transcript to this JSON file.")

    def handle(self, *args, **options):
        """Run each case on each model, then sum up."""
        if not (settings.AI_GATEWAY_URL and settings.AI_GATEWAY_TOKEN):
            message = "Set AI_GATEWAY_URL and AI_GATEWAY_TOKEN first."
            raise CommandError(message)
        model_api.LABEL["run"] = "eval"
        user = get_user_model().objects.filter(username=options["user"]).first()
        if user is None:
            message = f"No user named {options['user']}."
            raise CommandError(message)
        cases = [case for case in evals.CASES if not options["case"] or any(part in case.name for part in options["case"])]
        models = options["model"] or [settings.AI_MODEL]
        results = []
        for model in models:
            self.stdout.write(f"\n{model}")
            for case in cases:
                result = evals.run_case(case, user=user, model=model)
                results.append(result)
                self.stdout.write(self.line(result))
                self.stdout.flush()
        self.summary(results, models)
        if options["out"]:
            with Path(options["out"]).open("w") as file:
                json.dump([self.saved(result) for result in results], file, indent=1, default=str, ensure_ascii=False)

    def line(self, result):
        """Return one case's result on one line."""
        mark = "pass" if not result.problems else "FAIL"
        steps = ", ".join(call["name"] + (" (failed)" if call["failed"] else "") for call in result.calls) or "no tools"
        line = f"  {mark}  {result.case.name}  {result.seconds:.1f}s  ${result.cost:.4f}  [{steps}]"
        if result.problems:
            line += "\n        " + "; ".join(result.problems)
            line += f"\n        said: {' '.join(result.answer.split())[:300]}"
            if result.hosts:
                line += f"\n        served by: {', '.join(result.hosts)}"
        return line

    def summary(self, results, models):
        """Print each model's score and cost, the judgment calls, and the answers."""
        self.stdout.write("\nScores")
        for model in models:
            mine = [result for result in results if result.model == model]
            checked = [result for result in mine if not result.case.read]
            passed = sum(not result.problems for result in checked)
            cost = sum(result.cost for result in mine)
            seconds = sum(result.seconds for result in mine) / max(len(mine), 1)
            self.stdout.write(f"  {model}: {passed}/{len(checked)} passed, ${cost:.3f}, {seconds:.1f}s a case")
        for title, picked in (("Judgment calls", lambda case: case.decide), ("Answers to read", lambda case: case.read)):
            shown = [result for result in results if picked(result.case)]
            if not shown:
                continue
            self.stdout.write(f"\n{title}")
            for case in dict.fromkeys(result.case.name for result in shown):
                first = next(result.case for result in shown if result.case.name == case)
                self.stdout.write(f"  {case}: {first.decide or first.says[-1]}")
                for result in (result for result in shown if result.case.name == case):
                    mark = "" if first.read else ("pass  " if not result.problems else "FAIL  ")
                    self.stdout.write(f"    {result.model}: {mark}{' '.join(result.answer.split())}")

    def saved(self, result):
        """Return one result as JSON for the transcript file."""
        return {
            "case": result.case.name,
            "model": result.model,
            "says": result.case.says,
            "problems": result.problems,
            "cost": result.cost,
            "seconds": round(result.seconds, 1),
            "served_by": result.hosts,
            "transcript": result.transcript,
        }
