from django.contrib.auth import get_user_model
from django.db import connection
from django.test import TestCase
from django.utils import timezone

from ai.guide import history
from ai.models import Chat, Turn
from ai.tests.guide_support import Scripted, calls, tool_call, turn_of, words
from ai.tests.test_guide import GuideTestCase

NEW_DUNE, OLD_DUNE = "tmdb/movie/438631", "tmdb/movie/841"


def loose_ends(messages):
    """Return what the model API would refuse: a result with no call, or the reverse."""
    found, waiting = [], set()
    for message in messages:
        if message["role"] == "tool":
            if message["tool_call_id"] not in waiting:
                found.append(f"no call for {message['tool_call_id']}")
            waiting.discard(message["tool_call_id"])
            continue
        found += [f"no result for {call_id}" for call_id in waiting]
        waiting = {call["id"] for call in message.get("tool_calls") or []}
    return found + [f"no result for {call_id}" for call_id in waiting]


class HistoryTests(GuideTestCase):
    """What the model reads back is a chat the model API takes, however long it gets."""

    def setUp(self):
        super().setUp()
        self.movie("438631", "Dune", year=2021)
        self.movie("841", "Dune", year=1984)
        options = [{"title": NEW_DUNE}, {"title": OLD_DUNE}]
        self.asked = turn_of(self.say("log dune", calls(tool_call("ask", question="Which Dune?", options=options))))

    def talk_on(self):
        """Say more than the window holds, and check every chat the model was sent."""
        for number in range(history.HISTORY_TURNS + 2):
            self.say(f"message {number}", words("sure"))
            sent = [message for message in self.script.rounds[0] if message["role"] != "system"]
            self.assertEqual(loose_ends(sent), [], f"message {number}")
            self.assertEqual(sent[0]["role"], "user", f"message {number}")
        self.assertEqual(Turn.objects.filter(done=False).count(), 0)

    def test_a_question_they_tapped_an_answer_to_can_fall_out_of_it(self):
        log = calls(tool_call("log", title=NEW_DUNE))
        self.send({"turn": self.asked["id"], "pick": 0}, Scripted(log, lines=["hm"]))

        self.talk_on()

    def test_a_question_they_answered_in_words_can_fall_out_of_it(self):
        self.say("the new one", calls(tool_call("log", title=NEW_DUNE)))

        self.talk_on()


class DeployTests(TestCase):
    """The version before the guide runs on its tables until a deploy is done."""

    def test_the_older_version_can_still_start_a_chat(self):
        user = get_user_model().objects.create_user(username="deploy-user", password="strong-password-123")
        now = timezone.now().isoformat()

        with connection.cursor() as cursor:
            # What it sends: every column it knows, and not is_guide.
            cursor.execute("INSERT INTO ai_chat (user_id, created_at, updated_at) VALUES (%s, %s, %s)", [user.pk, now, now])

        self.assertFalse(Chat.objects.get(user=user).is_guide)
