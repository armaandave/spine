from collections import Counter, defaultdict
from types import SimpleNamespace

from django.conf import settings
from django.test import SimpleTestCase

from ai import guide_evals, model_api
from ai.guide import named, voice, why
from ai.guide_evals import GuideRun, Played


def run_of(*steps):
    """Return a run that played steps given as (line, trace, seconds)."""
    played = [Played(step="say 'x'", turn={"line": line}, trace=trace, seconds=seconds) for line, trace, seconds in steps]
    return GuideRun(user=None, request=None, first_new_log=1, played=played)


class EvalCheckTests(SimpleTestCase):
    """The checks the guide's eval makes of his lines and how long a step took."""

    def test_a_line_that_is_a_stand_in_fails_the_check(self):
        written = run_of(("sit a minute", {"voice_notes": ["n"]}, 2.0))
        shrug = run_of(("i'm here.", {"voice_notes": ["n", "n"], "stand_in": True}, 2.0))

        self.assertIsNone(guide_evals.not_a_stand_in(written))
        self.assertIn("stand-in", guide_evals.not_a_stand_in(shrug))

    def test_a_step_is_quick_enough_or_the_check_says_how_slow(self):
        run = run_of(("ok", {}, 9.6))

        self.assertIsNone(guide_evals.quicker_than(0, 10)(run))
        self.assertIn("9.6s", guide_evals.quicker_than(0, 6)(run))

    def test_small_talk_never_asks_them_to_say_it_again(self):
        asked = run_of(("say that again?", {}, 1.0))
        asked.played[0].turn.update(view=None, state="answered", replies=[], said="never mind")

        self.assertIn("say it again", guide_evals.talked(asked))

    def test_the_owners_own_line_for_a_rough_day_is_not_a_report(self):
        sat = run_of(("sit with me a minute. nothing to log, nothing to fix", {}, 1.0))
        sat.played[0].turn.update(view=None, state="answered", replies=[], said="i had a rough day")

        self.assertIsNone(guide_evals.talked(sat))


class VoiceSummaryTests(SimpleTestCase):
    """The eval says how often his voice needed a second try or fell back, and why."""

    def test_it_counts_second_tries_cut_back_lines_and_stand_ins_with_their_causes(self):
        steps = [
            ("fine", {"voice_notes": ["a"]}, 1.0),
            ("fine too", {"voice_notes": ["a", "a"], "voice_retry": "an invented number 12"}, 1.0),
            ("kept", {"voice_notes": ["a", "a"], "voice_retry": "no words", "voice_problem": "too long"}, 1.0),
            ("here", {"voice_notes": ["a", "a"], "voice_retry": "no words", "voice_problem": "no words", "stand_in": True}, 1.0),
            ("tapped", {}, 1.0),
        ]
        result = SimpleNamespace(case=SimpleNamespace(name="a-case"), played=run_of(*steps).played)

        head, *causes = guide_evals.voice_summary([result])

        self.assertIn("4 lines: 3 needed a second try, 1 were cut back, 1 were a stand-in (25.0 in 100", head)
        self.assertEqual(
            [cause.split(":")[0].strip() for cause in causes],
            ["retried", "settled", "stand-in"],
        )
        self.assertIn("an invented number 12", causes[0])


def costed(cost, *, written=0):
    """Return a model stream that says one word and ends with this cost."""

    def stream(_messages, _tools, *, model=None, **_extra):
        yield {"type": "text", "text": "x"}
        usage = {"cost": cost, "prompt_tokens": 100, "completion_tokens": 10, "prompt_tokens_details": {"cached_tokens": 60, "cache_write_tokens": written}}
        return model_api.Reply(model=model, text="x", usage=usage)

    return stream


class SpendTests(SimpleTestCase):
    """The eval says what the requests cost, by what each one was for."""

    def test_a_request_is_for_what_it_was_sent_as(self):
        said = "what should i watch"
        tool, fast, names = settings.AI_MODEL, settings.AI_FAST_MODEL, [{"role": "system", "content": named.PROMPT}, {"role": "user", "content": "{}"}]

        self.assertEqual(guide_evals.purpose_of(voice.messages_for([], said, "a note"), None, settings.AI_VOICE_MODEL), guide_evals.HIS_LINE)
        self.assertEqual(guide_evals.purpose_of(voice.messages_for([], said, why.ASK), None, settings.AI_VOICE_MODEL), guide_evals.POSTER_LINES)
        self.assertEqual(guide_evals.purpose_of(voice.messages_for([], said, why.ASK), None, tool), guide_evals.POSTER_LINES)
        self.assertEqual(guide_evals.purpose_of(names, None, tool), guide_evals.NAMES)
        self.assertEqual(guide_evals.purpose_of([{"role": "user", "content": said}], None, fast), guide_evals.STEERING)
        self.assertEqual(guide_evals.purpose_of([{"role": "user", "content": said}], [{"type": "function"}], tool), guide_evals.TOOL_ROUNDS)

    def test_what_each_request_cost_is_added_under_what_it_was_for_and_a_stopped_one_is_counted_apart(self):
        tally, spend = Counter(), defaultdict(Counter)
        stream = guide_evals.counted(costed(0.002), tally, spend)
        line = voice.messages_for([], "hi", "a note")

        model_api.collect(stream(line, None, model="voice-model"))
        model_api.collect(guide_evals.counted(costed(0.01, written=50), tally, spend)(line, None, model="voice-model"))
        stopped = stream(line, None, model="voice-model")
        next(stopped)
        stopped.close()

        self.assertEqual(tally["voice-model"], 3)
        row = spend[guide_evals.HIS_LINE]
        self.assertEqual((row["calls"], row["stopped"], row["cold"]), (2, 1, 1))
        self.assertAlmostEqual(row["cost"], 0.012)
        self.assertEqual((row["prompt"], row["cached"], row["out"]), (200, 120, 20))

    def test_the_summary_says_the_cost_part_by_part_a_turn_and_in_all(self):
        spend = {guide_evals.HIS_LINE: Counter(calls=4, cost=0.004, cold=1), guide_evals.POSTER_LINES: Counter(calls=2, cost=0.008)}
        results = [SimpleNamespace(requests=Counter(), played=run_of(("a", {}, 1.0), ("b", {}, 1.0)).played, spend=spend)]

        head, *lines = guide_evals.requests_summary(results)

        self.assertTrue(head.startswith("model requests:"))
        self.assertIn("cost, his line: $0.0040 in all, $0.00200 a turn, $0.00100 a call (4 calls, 1 cold, 0 stopped)", lines)
        self.assertIn("cost, lines under the posters: $0.0080 in all, $0.00400 a turn, $0.00400 a call (2 calls, 0 cold, 0 stopped)", lines)
        self.assertEqual(lines[-1], "cost, everything: $0.0120 in all, $0.00600 a turn")
