from datetime import timedelta

from django.apps import apps
from django.utils import timezone
from rest_framework import status

from ai import tools
from ai.guide import opening, voice
from ai.tests.test_guide import URL, GuideTestCase
from ai.tests.test_guide_fit import assert_row
from app.models import DiaryEntry, Item, MediaTypes, Status


class ChosenKindTests(GuideTestCase):
    """Choosing a kind on the type bar opens on it: what he holds, says and offers."""

    def title(self, kind, name, *, state, **fields):
        """Put a title of a kind in their library."""
        item = Item.objects.create(source="manual", media_type=kind, media_id=name, title=name, image="https://example.com/p.jpg", **fields)
        apps.get_model("app", kind).objects.create(user=self.user, item=item, status=state)
        return item

    def opening(self, kind):
        """Return the opening of a kind, and the names of what he holds."""
        page = self.client.get(f"{URL}?media_type={kind}").json()["opening"]
        return page, [held["media"]["title"] for held in (page["view"] or {"titles": []})["titles"]]

    def test_he_holds_what_they_are_in_the_middle_of_in_that_kind(self):
        self.title("book", "Dune", state=Status.IN_PROGRESS.value)
        self.title("game", "Hades", state=Status.IN_PROGRESS.value)
        self.title("game", "Celeste", state=Status.PLANNING.value)

        page, held = self.opening("game")

        self.assertEqual((held, page["media_type"]), (["Hades"], "game"))
        self.assertIn(page["line"], ("back to hades?", "still on hades?"))
        self.assertEqual(page["replies"], [{"text": "pick for me"}, {"text": "what's planned"}])

    def test_with_nothing_in_the_middle_he_holds_what_they_planned_that_is_out(self):
        self.title("game", "Grand Theft Auto VI", state=Status.PLANNING.value, release_date=timezone.localdate() + timedelta(days=90))
        self.title("game", "Celeste", state=Status.PLANNING.value)
        played = self.title("game", "Hades", state=Status.COMPLETED.value)
        DiaryEntry.objects.create(user=self.user, item=played, consumed_at=timezone.now())

        page, held = self.opening("game")

        self.assertEqual((held, page["line"]), (["Celeste"], "you planned this one. play it?"))
        self.assertEqual(page["replies"], [{"text": "pick for me"}, {"text": "games this year"}])

    def test_he_is_empty_handed_only_when_they_have_none(self):
        self.title("movie", "Heat", state=Status.COMPLETED.value)

        films, held = self.opening("movie")
        albums, none = self.opening("music")

        self.assertEqual((held, films["line"]), (["Heat"], "you know this one. more like it?"))
        self.assertEqual((none, albums["view"], albums["line"]), ([], None, "no albums yet. what's one you love"))

    def test_every_kinds_lines_and_replies_fit(self):
        longest = Item(title="A Very Long Title That Goes On", media_type=MediaTypes.TV.value)
        for kind in tools.TYPES:
            for why in opening.KIND_LINES:
                for items in ([longest], [longest] * 4):
                    with self.subTest(kind=kind, why=why, count=len(items)):
                        lines = {opening.kind_line(kind, why, items, seed) for seed in range(8)}
                        self.assertLessEqual(max(map(voice.lines_in, lines)), voice.SHORT_LINES)
                        replies = opening.replies_for(self.user, items, today=timezone.localdate(), media_type=kind, why=why)
                        assert_row(self, [chip["text"] for chip in replies])

    def test_a_kind_there_is_none_of_is_refused(self):
        self.assertEqual(self.client.get(f"{URL}?media_type=podcast").status_code, status.HTTP_400_BAD_REQUEST)
        self.assertEqual(self.client.get(f"{URL}?media_type=all").status_code, status.HTTP_200_OK)
