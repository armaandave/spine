from django.test import SimpleTestCase

from ai.api_calls import describe


class DescribeTests(SimpleTestCase):
    """An API error body reads as one plain line."""

    def test_tv_errors_read_as_their_message(self):
        body = {"error": {"code": "tv_action_unavailable", "message": "Log this first.", "fields": {}, "request_id": "abc"}}
        self.assertEqual(describe(body), "Log this first.")
