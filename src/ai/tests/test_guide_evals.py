from types import SimpleNamespace

from django.test import SimpleTestCase

from ai import guide_evals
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
