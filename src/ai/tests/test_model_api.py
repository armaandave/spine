import json
from unittest.mock import patch

import httpx
from django.test import SimpleTestCase, override_settings

from ai import model_api
from ai.tests.test_chat import run, tool_call

GATEWAY = "https://gateway.test/v1/account/spine"
RULES = {"type": "text", "text": "the rules", "cache_control": {"type": "ephemeral"}}
THOUGHT = {"type": "thinking", "thinking": "", "signature": "sig"}


def events(*events):
    """Return Claude's server-sent events as the lines of a reply."""
    return [line for event in events for line in (f"event: {event['type']}", f"data: {json.dumps(event)}", "")]


@override_settings(AI_GATEWAY_URL=GATEWAY, AI_GATEWAY_TOKEN="a-token")
class GatewayTests(SimpleTestCase):
    """Every model is asked through Spine's gateway, each in its own API's words."""

    def ask(self, messages, tools=None, **options):
        """Ask through a gateway that answers with nothing; return what it was sent."""
        sent = []

        def gateway(request):
            sent.append(request)
            return httpx.Response(200, text="data: [DONE]\n\n")

        with httpx.Client(transport=httpx.MockTransport(gateway)) as client:
            model_api.collect(model_api.stream(messages, tools, client=client, **options))
        request = sent[0]
        return request, json.loads(request.content)

    def test_claude_is_asked_through_anthropics_own_api(self):
        search = {"type": "function", "function": {"name": "search", "description": "Find titles.", "parameters": {"type": "object"}}}
        messages = [
            {"role": "system", "content": [RULES, {"type": "text", "text": "Today is Friday."}]},
            {"role": "user", "content": "log dune and heat"},
            {
                "role": "assistant",
                "content": "Checking.",
                "tool_calls": [tool_call("search", '{"query": "Dune"}', "toolu_1"), tool_call("search", '{"query": "Heat"}', "toolu_2")],
                "reasoning_details": [THOUGHT, {"type": "reasoning.text", "text": "another host's", "index": 0}],
            },
            {"role": "tool", "tool_call_id": "toolu_1", "content": "Dune (2021)"},
            {"role": "tool", "tool_call_id": "toolu_2", "content": "Heat (1995)"},
        ]

        request, body = self.ask(messages, [search], feature="guide-tools", model="anthropic/claude-haiku-5-5", reasoning={"enabled": False})

        self.assertEqual(str(request.url), f"{GATEWAY}/anthropic/v1/messages")
        self.assertEqual(request.headers["anthropic-version"], model_api.ANTHROPIC_VERSION)
        self.assertEqual(request.headers["cf-aig-authorization"], "Bearer a-token")
        self.assertEqual((body["model"], body["thinking"]), ("claude-haiku-5-5", {"type": "disabled"}))
        self.assertEqual(body["system"], [RULES, {"type": "text", "text": "Today is Friday."}], "the rules stay cached")
        self.assertEqual(body["tools"], [{"name": "search", "description": "Find titles.", "input_schema": {"type": "object"}}])
        self.assertEqual(
            body["messages"],
            [
                {"role": "user", "content": [{"type": "text", "text": "log dune and heat"}]},
                {
                    "role": "assistant",
                    "content": [
                        THOUGHT,
                        {"type": "text", "text": "Checking."},
                        {"type": "tool_use", "id": "toolu_1", "name": "search", "input": {"query": "Dune"}},
                        {"type": "tool_use", "id": "toolu_2", "name": "search", "input": {"query": "Heat"}},
                    ],
                },
                {
                    "role": "user",
                    "content": [
                        {"type": "tool_result", "tool_use_id": "toolu_1", "content": "Dune (2021)"},
                        {"type": "tool_result", "tool_use_id": "toolu_2", "content": "Heat (1995)"},
                    ],
                },
            ],
        )

    def test_claudes_effort_is_set_and_json_comes_from_the_prompt(self):
        _, body = self.ask([{"role": "user", "content": "hi"}], feature="guide-voice", model="anthropic/claude-sonnet-5-5", reasoning={"effort": "low"}, max_tokens=400, response_format={"type": "json_object"})

        self.assertEqual((body["output_config"], body["max_tokens"]), ({"effort": "low"}, 400))
        self.assertNotIn("response_format", body)

    def test_any_other_model_is_asked_through_the_openai_style_api(self):
        request, body = self.ask([{"role": "user", "content": "hi"}], feature="guide-steer", model="groq/openai/gpt-oss-120b", reasoning={"effort": "low"}, temperature=0.3)

        self.assertEqual(str(request.url), f"{GATEWAY}/compat/chat/completions")
        self.assertEqual(request.headers["cf-aig-authorization"], "Bearer a-token")
        self.assertEqual((body["model"], body["reasoning_effort"], body["temperature"]), ("groq/openai/gpt-oss-120b", "low", 0.3))
        self.assertNotIn("reasoning", body)

    def test_every_call_is_labelled_with_what_it_is_for(self):
        request, _ = self.ask([{"role": "user", "content": "hi"}], feature="chat")
        with patch.dict(model_api.LABEL, {"run": "eval"}):
            evaluated, _ = self.ask([{"role": "user", "content": "hi"}], feature="chat")

        self.assertEqual(json.loads(request.headers["cf-aig-metadata"]), {"feature": "chat"})
        self.assertEqual(json.loads(evaluated.headers["cf-aig-metadata"]), {"feature": "chat", "run": "eval"})

    @override_settings(AI_GATEWAY_TOKEN="")
    def test_with_no_token_nothing_is_asked(self):
        with self.assertRaisesMessage(model_api.NoModelError, model_api.NOT_SET_UP):
            model_api.collect(model_api.stream([], None, feature="chat"))


class ReadClaudeTests(SimpleTestCase):
    """Claude's streamed reply becomes words as they come, then the same Reply."""

    def test_its_words_tool_calls_thinking_and_usage(self):
        lines = events(
            {"type": "message_start", "message": {"usage": {"input_tokens": 40, "cache_read_input_tokens": 9000, "cache_creation_input_tokens": 0}}},
            {"type": "content_block_start", "index": 0, "content_block": {"type": "thinking", "thinking": "", "signature": ""}},
            {"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "sig"}},
            {"type": "content_block_stop", "index": 0},
            {"type": "content_block_start", "index": 1, "content_block": {"type": "text", "text": ""}},
            {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "Let me "}},
            {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "check."}},
            {"type": "ping"},
            {"type": "content_block_start", "index": 2, "content_block": {"type": "tool_use", "id": "toolu_9", "name": "search", "input": {}}},
            {"type": "content_block_delta", "index": 2, "delta": {"type": "input_json_delta", "partial_json": '{"query": "Du'}},
            {"type": "content_block_delta", "index": 2, "delta": {"type": "input_json_delta", "partial_json": 'ne"}'}},
            {"type": "content_block_start", "index": 3, "content_block": {"type": "tool_use", "id": "toolu_10", "name": "my_lists", "input": {}}},
            {"type": "message_delta", "delta": {"stop_reason": "tool_use"}, "usage": {"output_tokens": 30}},
            {"type": "message_stop"},
        )

        events_seen, reply = run(model_api.read_claude(iter(lines), "anthropic/claude-haiku-5-5"))

        self.assertEqual([event["text"] for event in events_seen], ["Let me ", "check."])
        self.assertEqual(reply.text, "Let me check.")
        self.assertEqual(reply.tool_calls, [tool_call("search", '{"query": "Dune"}', "toolu_9"), tool_call("my_lists", "{}", "toolu_10")])
        self.assertEqual(reply.reasoning_details, [THOUGHT], "sent back unchanged with the tool results")
        self.assertEqual(reply.finish, "tool_calls")
        self.assertEqual(reply.usage, {"prompt_tokens": 9040, "completion_tokens": 30, "prompt_tokens_details": {"cached_tokens": 9000, "cache_write_tokens": 0}})

    def test_a_reply_cut_off_by_its_token_limit_says_so(self):
        lines = events({"type": "message_start", "message": {"usage": {}}}, {"type": "message_delta", "delta": {"stop_reason": "max_tokens"}, "usage": {"output_tokens": 400}})

        self.assertEqual(run(model_api.read_claude(iter(lines), "anthropic/claude-sonnet-5-5"))[1].finish, "length")
