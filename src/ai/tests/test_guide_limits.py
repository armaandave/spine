from contextlib import nullcontext
from time import monotonic
from types import SimpleNamespace

from django.test import SimpleTestCase, override_settings

from ai import model_api


@override_settings(AI_API_KEY="fake")
class DeadlineTests(SimpleTestCase):
    """A reply has a time to come in, whatever its host does."""

    def test_a_host_that_only_keeps_the_line_open_is_given_up_on(self):
        def comments():
            while True:
                yield ": still working"

        response = SimpleNamespace(status_code=200, iter_lines=comments)
        client = SimpleNamespace(stream=lambda *_, **__: nullcontext(response))

        with self.assertRaisesMessage(model_api.ModelError, model_api.NO_ANSWER):
            model_api.collect(model_api.stream([], None, client=client, deadline=monotonic() + 0.05))
