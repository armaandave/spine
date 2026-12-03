from datetime import UTC, date, datetime, timedelta

from ai.guide.scene import shows_of
from ai.models import Turn
from ai.tests.guide_support import calls, last_result, tool_call, turn_of
from ai.tests.test_guide import URL, GuideTestCase
from ai.tests.test_guide_counts import log
from app.models import DiaryEntry, Item, MediaTypes, Movie, Sources, Status

YEAR_START = date(2026, 1, 1)


class EverythingBehindAGridTests(GuideTestCase):
    """A grid says how many titles there are, and its "+N" page has every one."""

    def hold(self, read, **arguments):
        """Have the model read something and hold it; return the turn."""
        return turn_of(self.say("show me", calls(tool_call(read, **arguments)), calls(tool_call("answer", hold="titles", facts="x"))))

    def pages(self, turn):
        """Return the "+N" page's count, and every title behind it, page by page."""
        rows, page, count = [], 1, None
        while page:
            response = self.client.get(f"{URL}turns/{turn['id']}/titles/?page={page}")
            self.assertEqual(response.status_code, 200)
            body = response.json()
            rows, page, count = rows + body["results"], body["next"], body["count"]
        return count, rows

    def test_every_title_they_logged_is_behind_it_however_many_the_model_read(self):
        for number in range(120):
            log(self.user, f"Film {number}", YEAR_START + timedelta(days=number), None if number % 2 else 4, media_id=number + 1)
        # Logged again: one more log, not one more title.
        log(self.user, "Film 0", date(2026, 6, 1), 5, media_id=1)

        turn = self.hold("my_diary", **{"from": "2026-01-01", "limit": 100})

        self.assertEqual((last_result(self.script.rounds[1])["count"], last_result(self.script.rounds[1])["titles"]), (121, 120))
        self.assertEqual(turn["view"]["total"], 120)
        count, rows = self.pages(turn)
        self.assertEqual((count, len({row["media"]["ref"]["media_id"] for row in rows})), (120, 120))
        self.assertEqual(sorted({row["stars"] for row in rows}, key=str), ["4.0", "5.0", None])

    def test_a_turn_that_kept_no_stars_as_the_word_none_still_opens(self):
        film = log(self.user, "Heat", date(2026, 2, 1), 4, media_id=949)
        turn = self.hold("my_diary")
        Turn.objects.filter(pk=turn["id"]).update(held_stars={str(film.pk): "None"})

        self.assertEqual(self.pages(turn)[0], 1)

    def test_a_big_shelf_is_all_there_too(self):
        films = Item.objects.bulk_create(
            Item(source=Sources.TMDB.value, media_type=MediaTypes.MOVIE.value, media_id=str(number), title=f"Film {number}", image="")
            for number in range(1, 131)
        )
        Movie.objects.bulk_create(Movie(user=self.user, item=film, status=Status.PLANNING.value) for film in films)

        turn = self.hold("my_library", status="planning", type="movie")

        self.assertEqual((turn["view"]["total"], self.pages(turn)[0]), (130, 130))

    def test_a_show_logged_episode_by_episode_is_one_title_and_a_film_of_its_number_another(self):
        made = {"source": Sources.TMDB.value, "media_id": "77", "image": ""}
        Item.objects.create(**made, media_type=MediaTypes.TV.value, title="A Show")
        film = log(self.user, "A Film", date(2026, 2, 1), media_id=77)
        episodes = [
            Item.objects.create(**made, media_type=MediaTypes.EPISODE.value, title=f"E{number}", season_number=1, episode_number=number)
            for number in range(1, 13)
        ]
        for number, episode in enumerate(episodes, 1):
            DiaryEntry.objects.create(user=self.user, item=episode, consumed_at=datetime(2026, 3, number, 12, tzinfo=UTC))

        turn = self.hold("my_diary")

        self.assertEqual([held["media"]["title"] for held in turn["view"]["titles"]], ["A Show", "A Film"])
        with self.assertNumQueries(2):
            shows_of([film.pk, *(episode.pk for episode in episodes)])
