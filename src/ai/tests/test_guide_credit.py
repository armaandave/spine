import json
from unittest.mock import patch

import httpx
from django.test import SimpleTestCase, override_settings

from ai import model_api
from ai.guide import failures
from ai.models import Turn
from ai.tests.guide_support import events_of, turn_of
from ai.tests.test_guide import URL, GuideTestCase
from lists.models import CustomList

NO_CREDIT = {"success": False, "error": [{"code": 2021, "message": "Insufficient unified billing credits"}]}


@override_settings(AI_GATEWAY_URL="https://gateway.test/v1/account/spine", AI_GATEWAY_TOKEN="a-token")
class NoCreditTests(SimpleTestCase):
    """Credit that has run out is told from a host that failed, and left alone."""

    def setUp(self):
        self.enterContext(patch.object(model_api, "_out_until", 0.0))

    def ask(self, *answers):
        """Ask the model with a host that answers with these; return what it raised."""
        left = list(answers)

        def host(_request):
            status, body = left.pop(0)
            return httpx.Response(status, text=body)

        with httpx.Client(transport=httpx.MockTransport(host)) as client, self.assertRaises(model_api.ModelError) as raised:
            model_api.collect(model_api.stream([], None, feature="test", client=client))
        return raised.exception

    def test_however_the_host_says_it_the_log_says_it_once_and_plainly(self):
        stopped = {"type": "error", "error": {"code": 402, "message": "Insufficient unified billing credits"}}
        for status, body in ((402, json.dumps(NO_CREDIT)), (200, f"data: {json.dumps(stopped)}\n\n")):
            model_api._out_until = 0.0
            with self.subTest(status=status), self.assertLogs("ai.model_api", "INFO") as logs:
                first, second = self.ask((status, body)), self.ask()

                self.assertIsInstance(first, model_api.NoModelError)
                self.assertIsInstance(second, model_api.NoModelError, "and nothing was asked again")
                self.assertEqual(str(first), model_api.NO_ANSWER, "the older chat says what it always did")
                self.assertEqual([line.split(": ")[0] for line in logs.output], ["ERROR:ai.model_api:The AI Gateway has no credit left"])

    def test_any_other_failure_is_only_that_hosts(self):
        with self.assertLogs("ai.model_api", "WARNING"):
            error = self.ask((429, json.dumps({"error": {"code": 429, "message": "slow down"}})))

        self.assertNotIsInstance(error, model_api.NoModelError)


@override_settings(AI_GATEWAY_URL="https://gateway.test/v1/account/spine", AI_GATEWAY_TOKEN="a-token")
class NoCreditTurnTests(GuideTestCase):
    """With no credit he says so his own way, after one request and one log line."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(model_api, "_out_until", 0.0))
        self.asked = []
        client = httpx.Client(transport=httpx.MockTransport(self.host))
        self.addCleanup(client.close)
        self.enterContext(patch.object(model_api, "warm_client", return_value=client))

    def host(self, request):
        """Answer every request as the gateway does once the credit has run out."""
        self.asked.append(json.loads(request.content)["model"])
        return httpx.Response(402, json=NO_CREDIT)

    def message(self, text):
        """Send a message with the real model API; return the events."""
        return events_of(self.client.post(URL, {"message": text}, format="json"))

    def test_a_message_is_one_request_one_log_line_and_his_own_words(self):
        with self.assertLogs("ai", "WARNING") as logs:
            events = [self.message("hey there")[-1], self.message("anyone home")[-1]]

        self.assertEqual(events, [{"type": "error", "message": failures.NO_MODEL}] * 2)
        self.assertEqual((len(self.asked), len(logs.output)), (1, 1))
        self.assertFalse(Turn.objects.exists(), "the app gives them their words back")

    def test_it_is_asked_again_once_some_time_has_passed(self):
        with self.assertLogs("ai", "WARNING"), patch.object(model_api, "OUT_FOR", 0):
            self.message("hey there")
            self.message("hey there")

        self.assertEqual(len(self.asked), 2)

    def test_what_the_code_answers_itself_it_still_answers(self):
        CustomList.objects.create(owner=self.user, name="Crime")

        with self.assertLogs("ai", "WARNING") as logs:
            turn = turn_of(self.message("how many lists do i have"))

        self.assertEqual((turn["line"], len(self.asked), len(logs.output)), ("1 list", 1, 1))
