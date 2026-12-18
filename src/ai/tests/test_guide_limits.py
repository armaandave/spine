import threading
from contextlib import nullcontext
from time import monotonic
from types import SimpleNamespace
from unittest.mock import patch

from django.db import connection
from django.test import SimpleTestCase, override_settings

from ai import model_api
from ai.guide import engine, failures, voice
from ai.model_api import Reply
from ai.models import Turn
from ai.tests.guide_support import Scripted, calls, kinds_of, tool_call, turn_of, words
from ai.tests.test_guide import GuideTestCase

LOST = {"type": "error", "message": failures.LOST}


@override_settings(AI_GATEWAY_URL="https://gateway.test/v1/account/spine", AI_GATEWAY_TOKEN="a-token")
class DeadlineTests(SimpleTestCase):
    """A reply has a time to come in, whatever its host does."""

    def test_a_host_that_only_keeps_the_line_open_is_given_up_on(self):
        def comments():
            while True:
                yield ": still working"

        response = SimpleNamespace(status_code=200, iter_lines=comments)
        client = SimpleNamespace(stream=lambda *_, **__: nullcontext(response))

        with self.assertRaisesMessage(model_api.ModelError, model_api.NO_ANSWER):
            model_api.collect(model_api.stream([], None, feature="test", client=client, deadline=monotonic() + 0.05))


class TurnLimitTests(GuideTestCase):
    """A turn ends in time, asks for only so much, and holds nothing while it waits."""

    def test_a_model_that_never_answers_ends_the_turn_in_its_time(self):
        answered = threading.Event()
        self.addCleanup(answered.set)
        began = monotonic()

        with patch("ai.guide.engine.TURN_LIMIT", 0.1):
            events = self.say("hi", lambda _messages: answered.wait(10) and Reply(model="late", text="hey"))

        self.assertEqual(events[-1], LOST)
        self.assertLess(monotonic() - began, 5)
        self.assertFalse(Turn.objects.exists())

    def test_the_model_and_his_voice_each_have_a_time_to_answer_in(self):
        asked = []

        class Timed(Scripted):
            def __call__(self, messages, tools, *, deadline, **extra):
                asked.append(deadline - monotonic())
                return super().__call__(messages, tools, **extra)

        self.send({"message": "hi"}, Timed(words("yo"), lines=["hey"]))
        with patch("ai.guide.engine.TURN_LIMIT", 1):
            self.send({"message": "hi"}, Timed(words("yo"), lines=[model_api.ModelError("down")], fallback="hey"))

        # The voice and the tool model that writes beside it have the line's whole time.
        limits = [engine.TURN_LIMIT, voice.LINE_TIME, 1, engine.LINE_LEAST, engine.LINE_LEAST]
        self.assertEqual([limit for limit, left in zip(limits, asked, strict=True) if not limit - 1 < left <= limit], [])

    def test_a_turn_a_newer_message_overtook_asks_nothing_more(self):
        def overtaken(*_, **__):
            Turn.objects.create(chat=Turn.objects.get().chat, said="never mind that")
            return {"results": []}

        with patch("ai.tools.api_calls.call", overtaken):
            events = self.say("which list has heat", calls(tool_call("my_lists")), words("two of them"))

        self.assertEqual((len(self.script.rounds), events[-1]), (1, LOST))
        self.assertEqual(Turn.objects.get().said, "never mind that")

    def test_no_connection_is_held_while_a_model_is_waited_for(self):
        done, free = [], threading.Event()

        def query(execute, *args):
            done.append("query")
            free.clear()
            return execute(*args)

        def given_back():
            done.append("given back")
            free.set()

        def thinks(_messages):
            self.assertTrue(free.wait(5))
            return Reply(model="fake", text="yo")

        class Listening(Scripted):
            def speak(self, messages):
                done.append("his line")
                return super().speak(messages)

        with patch("ai.guide.engine.give_back_connections", given_back), connection.execute_wrapper(query):
            events = self.send({"message": "hi"}, Listening(thinks, lines=["hey"]))

        self.assertEqual(kinds_of(events)[-1], "turn_done")
        self.assertEqual(done[done.index("his line") - 1], "given back")

    def test_one_round_reads_and_changes_only_so_much(self):
        films = [self.movie(str(number), f"Film {number}", year=2000) for number in range(engine.MOST_CHANGES + 1)]
        reads = [tool_call("my_lists") for _ in range(engine.MOST_READS + 2)]
        logs = [tool_call("log", title=f"tmdb/movie/{film.media_id}") for film in films]

        self.say("look up all of these", calls(*reads), words("found none"))
        read = [message["content"] for message in self.script.rounds[1] if message.get("role") == "tool"]
        turn = turn_of(self.say("log all of those", calls(*logs), words("thats a lot")))
        changed = [message["content"] for message in self.script.rounds[1] if message.get("role") == "tool"][-len(logs) :]

        self.assertEqual([engine.TOO_MANY_READS in text for text in read], [False] * engine.MOST_READS + [True, True])
        self.assertEqual({engine.TOO_MANY_CHANGES in text for text in changed}, {True})
        self.assertEqual(turn["state"], Turn.ANSWERED)
