import json

import httpx
from django.test import SimpleTestCase, override_settings

from ai import model_api
from ai.models import Turn
from ai.tests.guide_support import calls, tool_call, words
from ai.tests.test_guide import GuideTestCase

THEIRS = "my dad died and heat was his film"


@override_settings(AI_GATEWAY_URL="https://gateway.test/v1/account/spine", AI_GATEWAY_TOKEN="a-token")
class ModelHostTests(SimpleTestCase):
    """What is sent to a model is kept by nobody: not the gateway, not our logs."""

    def ask(self, status, body, model=None):
        """Ask a model whose host answers with this; return the request it was sent."""
        sent = []

        def host(request):
            sent.append(request)
            return httpx.Response(status, text=body)

        with httpx.Client(transport=httpx.MockTransport(host)) as client:
            asked = model_api.stream([{"role": "user", "content": THEIRS}], None, feature="test", model=model, client=client)
            if status == 200 and "error" not in body:
                model_api.collect(asked)
            else:
                with self.assertRaises(model_api.ModelError):
                    model_api.collect(asked)
        return sent[0]

    def test_only_hosts_that_keep_nothing_are_asked_and_the_gateway_logs_nothing(self):
        for model in ("anthropic/claude-haiku-5-5", "groq/openai/gpt-oss-120b"):
            with self.subTest(model=model):
                headers = self.ask(200, "data: [DONE]\n\n", model).headers

                self.assertEqual((headers["cf-aig-zdr"], headers["cf-aig-collect-log"]), ("true", "false"))

    def test_the_log_says_why_a_host_failed_and_none_of_what_it_was_sent(self):
        error = {"error": {"code": 403, "message": "Your input was flagged", "metadata": {"flagged_input": THEIRS}}}
        for status, body in ((403, json.dumps(error)), (200, f"data: {json.dumps(error)}\n\n")):
            with self.subTest(status=status), self.assertLogs("ai.model_api", "INFO") as logs:
                self.ask(status, body)

            self.assertIn("Your input was flagged", logs.output[0])
            self.assertNotIn(THEIRS, logs.output[0])


class KeptTests(GuideTestCase):
    """A turn keeps what the app shows and goes on with, not how it came about."""

    @override_settings(AI_GUIDE_TRACE=False)
    def test_in_production_a_turn_keeps_only_what_the_ones_after_it_need(self):
        self.movie("949", "Heat", year=1995)
        log = calls(tool_call("log", title="tmdb/movie/949"))

        self.say("watched heat last weekend", log, lines=("which day?",))
        self.say("log heat", log)
        self.say(THEIRS, words("oh no"), lines=("im sorry",))

        self.assertEqual([list(turn.trace) for turn in Turn.objects.all()], [["day"], ["reaction_at"], []])
