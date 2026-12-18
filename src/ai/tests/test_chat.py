import json
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import RequestFactory, TestCase
from rest_framework import status
from rest_framework.test import APIClient

from ai import chat, model_api
from ai.models import Chat, ChatMessage
from lists.models import CustomList

URL = "/api/v1/ai/chat/"


def run(generator):
    """Run a generator to its end; return what it yielded and what it returned."""
    events = []
    try:
        while True:
            events.append(next(generator))
    except StopIteration as stop:
        return events, stop.value


def tool_call(name, arguments="{}", call_id="call_1"):
    """Return a tool call as the model API sends it."""
    return {"id": call_id, "type": "function", "function": {"name": name, "arguments": arguments}}


class FakeModel:
    """Answers with scripted replies (the last repeats) and keeps what it was sent."""

    def __init__(self, *replies):
        """Keep the replies to give, in order."""
        self.replies = list(replies)
        self.sent = []

    def stream(self, messages, tools, *, feature, model=None):
        self.sent.append(list(messages))
        reply = self.replies.pop(0) if len(self.replies) > 1 else self.replies[0]
        if isinstance(reply, Exception):
            raise reply
        if reply.text:
            yield {"type": "text", "text": reply.text}
        return reply


class ReadStreamTests(TestCase):
    """The model's streamed reply becomes words as they come, then one whole reply."""

    def test_pieces_join_into_words_tool_calls_and_reasoning(self):
        pieces = [
            {"delta": {"role": "assistant", "content": "Let me "}},
            {"delta": {"content": "check.", "reasoning_details": [{"type": "reasoning.text", "text": "Need ", "index": 0}]}},
            {"delta": {"reasoning_details": [{"type": "reasoning.text", "text": "a search.", "index": 0}]}},
            {"delta": {"tool_calls": [{"index": 0, "id": "call_9", "type": "function", "function": {"name": "search", "arguments": ""}}]}},
            {"delta": {"tool_calls": [{"index": 0, "function": {"arguments": '{"query": "Du'}}]}},
            {"delta": {"tool_calls": [{"index": 0, "function": {"arguments": 'ne"}'}}]}},
        ]
        lines = [": keep-alive", ""]
        lines += [f"data: {json.dumps({'choices': [piece]})}" for piece in pieces]
        lines += [f"data: {json.dumps({'choices': [], 'provider': 'Host', 'usage': {'cost': 0.0001}})}", "data: [DONE]"]

        events, reply = run(model_api.read_stream(iter(lines), "fake/model"))

        self.assertEqual([event["text"] for event in events], ["Let me ", "check."])
        self.assertEqual(reply.text, "Let me check.")
        self.assertEqual(reply.tool_calls, [tool_call("search", '{"query": "Dune"}', "call_9")])
        self.assertEqual(reply.reasoning_details, [{"type": "reasoning.text", "text": "Need a search.", "index": 0}])
        self.assertEqual(reply.usage, {"cost": 0.0001, "provider": "Host"})


class TurnTests(TestCase):
    """One turn runs the tools the model asks for until it answers in words."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="chat-user", password="strong-password-123")
        self.chat = Chat.objects.create(user=self.user)
        self.request = RequestFactory().post(URL)

    def turn(self, model, text="What lists do I have?"):
        with patch("ai.model_api.stream", model.stream):
            events, _ = run(chat.turn(self.chat, text, request=self.request))
        return events

    def test_a_tool_runs_and_its_result_goes_back_to_the_model(self):
        model = FakeModel(
            model_api.Reply(model="fake", tool_calls=[tool_call("my_lists")]),
            model_api.Reply(model="fake", text="You have no lists yet."),
        )

        events = self.turn(model)

        self.assertEqual([event["type"] for event in events], ["step", "text", "done"])
        self.assertEqual(events[0]["tool"], "my_lists")
        result = model.sent[1][-1]
        self.assertEqual(result["role"], "tool")
        self.assertEqual(json.loads(result["content"]), {"lists": []})
        saved = [message.data["role"] for message in self.chat.messages.all()]
        self.assertEqual(saved, ["user", "assistant", "tool", "assistant"])

    def test_a_turn_stops_after_the_most_rounds(self):
        model = FakeModel(model_api.Reply(model="fake", tool_calls=[tool_call("my_lists")]))

        events = self.turn(model)

        self.assertEqual(events[-1], {"type": "error", "message": chat.TOO_MANY_STEPS})
        self.assertEqual(len(model.sent), chat.MAX_ROUNDS)

    def test_a_bad_tool_call_goes_back_to_the_model_as_an_error(self):
        model = FakeModel(
            model_api.Reply(
                model="fake",
                tool_calls=[tool_call("no_such_tool"), tool_call("search", "{not json", call_id="call_2")],
            ),
            model_api.Reply(model="fake", text="Sorry, let me try again."),
        )

        self.turn(model)

        results = [json.loads(message["content"]) for message in model.sent[1] if message["role"] == "tool"]
        self.assertEqual(len(results), 2)
        self.assertTrue(all("error" in result for result in results))

    def test_a_model_failure_ends_the_turn_and_keeps_the_message(self):
        model = FakeModel(model_api.ModelError(model_api.NO_ANSWER))

        events = self.turn(model)

        self.assertEqual(events, [{"type": "error", "message": model_api.NO_ANSWER}])
        self.assertEqual([message.data["role"] for message in self.chat.messages.all()], ["user"])

    def test_an_empty_reply_is_an_error_and_isnt_saved(self):
        model = FakeModel(model_api.Reply(model="fake"))

        events = self.turn(model)

        self.assertEqual(events, [{"type": "error", "message": model_api.NO_ANSWER}])
        self.assertEqual([message.data["role"] for message in self.chat.messages.all()], ["user"])

    def test_a_question_ends_the_turn_and_the_pick_answers_it(self):
        lists = [CustomList.objects.create(owner=self.user, name=name) for name in ("Comfort", "Best of 2025")]
        options = json.dumps({"question": "Which list?", "options": [{"list_id": lists[0].pk}, {"list_id": lists[1].pk}]})
        model = FakeModel(
            model_api.Reply(model="fake", tool_calls=[tool_call("ask", options)]),
            model_api.Reply(model="fake", text="Added it to Best of 2025."),
        )

        asked = self.turn(model, "Add Arrival to my list")
        with patch("ai.model_api.stream", model.stream):
            answered, _ = run(chat.turn(self.chat, request=self.request, pick=1))

        self.assertEqual([event["type"] for event in asked], ["ask", "done"])
        self.assertEqual([option["title"] for option in asked[0]["options"]], ["Comfort", "Best of 2025"])
        self.assertEqual(json.loads(model.sent[1][-1]["content"]), {"picked": {"list_id": lists[1].pk}})
        self.assertEqual([event["type"] for event in answered], ["text", "done"])

    def test_nothing_runs_beside_a_question(self):
        comfort = CustomList.objects.create(owner=self.user, name="Comfort")
        options = json.dumps({"question": "Which list?", "options": [{"list_id": comfort.pk}]})
        model = FakeModel(
            model_api.Reply(
                model="fake",
                tool_calls=[tool_call("ask", options), tool_call("create_list", '{"name": "Guess"}', call_id="call_2")],
            ),
        )

        events = self.turn(model, "Add Arrival to my list")

        self.assertEqual([event["type"] for event in events], ["ask", "done"])
        self.assertFalse(CustomList.objects.filter(name="Guess").exists())

    def test_nothing_runs_beside_a_question_that_failed(self):
        model = FakeModel(
            model_api.Reply(
                model="fake",
                tool_calls=[
                    tool_call("create_list", '{"name": "Guess"}'),
                    tool_call("ask", '{"question": "Which list?", "options": []}', call_id="call_2"),
                ],
            ),
            model_api.Reply(model="fake", text="Which list do you mean?"),
        )

        self.turn(model, "Add Arrival to my list")

        results = {message["tool_call_id"]: json.loads(message["content"]) for message in model.sent[1] if message["role"] == "tool"}
        self.assertEqual(results["call_1"], {"error": chat.QUESTION_FAILED})
        self.assertFalse(CustomList.objects.filter(name="Guess").exists())

    def test_words_instead_of_a_pick_answer_the_question(self):
        ChatMessage.objects.create(chat=self.chat, data={"role": "user", "content": "Log Dune"})
        ChatMessage.objects.create(chat=self.chat, data={"role": "assistant", "content": None, "tool_calls": [tool_call("ask")]})
        model = FakeModel(model_api.Reply(model="fake", text="The book it is."))

        self.turn(model, "the book")

        self.assertEqual([message["role"] for message in model.sent[0][1:]], ["user", "assistant", "tool", "user"])
        self.assertEqual(model.sent[0][-2]["content"], chat.NO_PICK)

    def test_a_tool_call_left_without_a_result_gets_one(self):
        for data in (
            {"role": "user", "content": "Log two things."},
            {"role": "assistant", "content": None, "tool_calls": [tool_call("log"), tool_call("log", call_id="call_2")]},
            {"role": "tool", "tool_call_id": "call_1", "content": "{}"},
            {"role": "user", "content": "Hello?"},
        ):
            ChatMessage.objects.create(chat=self.chat, data=data)

        messages = chat.history(self.chat)

        self.assertEqual([message["role"] for message in messages], ["user", "assistant", "tool", "tool", "user"])
        self.assertEqual(messages[3], {"role": "tool", "tool_call_id": "call_2", "content": chat.NOT_RUN})

    def test_the_model_reads_back_only_the_latest_turns(self):
        for number in range(chat.HISTORY_TURNS + 2):
            ChatMessage.objects.create(chat=self.chat, data={"role": "user", "content": f"Message {number}"})
            ChatMessage.objects.create(chat=self.chat, data={"role": "assistant", "content": f"Answer {number}"})

        messages = chat.history(self.chat)

        self.assertEqual(len(messages), chat.HISTORY_TURNS * 2)
        self.assertEqual(messages[0], {"role": "user", "content": "Message 2"})


class ChatEndpointTests(TestCase):
    """The chat answers only people who turned AI on, as a stream of events."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="chat-user", password="strong-password-123")
        self.client = APIClient()
        self.client.force_authenticate(self.user)

    def test_ai_must_be_on(self):
        response = self.client.post(URL, {"message": "Hi"}, format="json")

        self.assertEqual(response.status_code, status.HTTP_403_FORBIDDEN)
        self.assertFalse(Chat.objects.exists())

    def test_the_answer_streams_as_events_and_the_chat_is_saved(self):
        self.user.ai_enabled = True
        self.user.save(update_fields=["ai_enabled"])
        model = FakeModel(model_api.Reply(model="fake", text="Hi there."))

        with patch("ai.model_api.stream", model.stream):
            response = self.client.post(URL, {"message": "Hi"}, format="json")
            body = b"".join(response.streaming_content).decode()

        self.assertEqual(response["Content-Type"], "text/event-stream")
        self.assertEqual(response["X-Accel-Buffering"], "no")
        events = [json.loads(line.removeprefix("data: ")) for line in body.split("\n\n") if line]
        saved = Chat.objects.get(user=self.user)
        self.assertEqual(
            events,
            [{"type": "chat", "id": saved.pk}, {"type": "text", "text": "Hi there."}, {"type": "done"}],
        )

    def test_a_pick_needs_its_chat(self):
        self.user.ai_enabled = True
        self.user.save(update_fields=["ai_enabled"])

        response = self.client.post(URL, {"pick": 0}, format="json")

        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)

    def test_someone_elses_chat_is_not_found(self):
        self.user.ai_enabled = True
        self.user.save(update_fields=["ai_enabled"])
        other = get_user_model().objects.create_user(username="other-user", password="strong-password-123")
        theirs = Chat.objects.create(user=other)

        response = self.client.post(URL, {"message": "Hi", "chat": theirs.pk}, format="json")

        self.assertEqual(response.status_code, status.HTTP_404_NOT_FOUND)

    def test_the_guides_chat_is_not_one_of_these(self):
        self.user.ai_enabled = True
        self.user.save(update_fields=["ai_enabled"])
        guides = Chat.objects.create(user=self.user, is_guide=True)

        response = self.client.post(URL, {"message": "Hi", "chat": guides.pk}, format="json")

        self.assertEqual(response.status_code, status.HTTP_404_NOT_FOUND)
