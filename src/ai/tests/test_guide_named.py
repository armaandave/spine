"""A length they ask for holds games, books and albums to what their providers say."""

import json
import threading
from unittest.mock import patch

from django.test import SimpleTestCase

from ai import model_api
from ai.guide import named, picks
from ai.tests.test_guide_picks import PicksTestCase
from app.models import Item, MediaTypes, Sources

HOUR = 3600
WEEKEND = 960
SOURCES = {"game": Sources.IGDB.value, "book": Sources.HARDCOVER.value, "music": Sources.MUSICBRAINZ.value}


def beat(hours):
    """Return an IGDB page saying a game takes this long: its time to beat."""
    return {"time_to_beat": {"hastily": hours * HOUR // 2, "normally": hours * HOUR, "completely": hours * HOUR * 2}}


class MinutesTests(SimpleTestCase):
    """What a title takes is what its provider says, in minutes."""

    def test_a_game_takes_its_normal_time_to_beat_and_else_the_next_that_is_there(self):
        game = Item(media_type="game")

        self.assertEqual(picks.minutes_of(game, beat(5)), 300)
        self.assertEqual(picks.minutes_of(game, {"time_to_beat": {"hastily": 3 * HOUR}}), 180)
        self.assertIsNone(picks.minutes_of(game, {"time_to_beat": {}}))
        self.assertIsNone(picks.minutes_of(game, None))

    def test_a_book_takes_a_minute_and_a_half_a_page(self):
        self.assertEqual(picks.minutes_of(Item(media_type="book", total_pages=300), None), 450)
        self.assertEqual(picks.minutes_of(Item(media_type="book"), {"details": {"number_of_pages": 200}}), 300)
        self.assertEqual(picks.minutes_of(Item(media_type="book"), {"max_progress": 100}), 150)
        self.assertIsNone(picks.minutes_of(Item(media_type="book"), {"details": {}}))

    def test_an_album_takes_its_runtime_or_all_its_tracks_and_never_part_of_them(self):
        album = Item(media_type="music")
        tracks = [{"length_ms": 600000}, {"length_ms": 1200000}]

        self.assertEqual(picks.minutes_of(album, {"runtime": 42}), 42)
        self.assertEqual(picks.minutes_of(album, {"music": {"representative_release": {"media": [{"tracks": tracks}]}}}), 30)
        self.assertIsNone(picks.minutes_of(album, {"music": {"representative_release": {"media": [{"tracks": [*tracks, {}]}]}}}))

    def test_a_film_is_read_as_it_was(self):
        self.assertEqual(picks.minutes_of(Item(media_type="movie", runtime_minutes=95), None), 95)
        self.assertEqual(picks.minutes_of(Item(media_type="movie"), {"details": {"runtime": "1h 40m"}}), 100)


class LengthTestCase(PicksTestCase):
    """Games, books and albums are on this week's lists, with their providers' pages."""

    def setUp(self):
        super().setUp()
        # The model names nothing unless a test has it: these are about the pages.
        self.ask = self.enterContext(patch("ai.guide.named.ask", return_value={}))

    def trending(self, kind, title, page, **fields):
        """Put a title of this kind on this week's list, with its provider page."""
        self.number += 1
        item = Item.objects.create(
            source=SOURCES[kind],
            media_type=kind,
            media_id=str(self.number),
            title=title,
            image="https://example.com/cover.jpg",
            release_date=self.today,
            release_year=self.today.year,
            **fields,
        )
        self.pages[item.media_id] = page
        self.trend(item, self.number)
        return item

    def offered(self, kind, **asked):
        """Return (title, reason) of the picks for a kind, in the order offered."""
        return [(title, reason) for title, _, reason in self.choose(kinds=[kind], **asked)]


class LengthTests(LengthTestCase):
    """What is offered fits the length, by the provider's own word."""

    def test_a_long_game_is_out_when_its_page_has_the_hours(self):
        self.trending("game", "Endless Quest", beat(60))
        self.trending("game", "Weekend Gem", beat(6))

        self.assertEqual(self.offered("game", max_minutes=WEEKEND), [("Weekend Gem", "about six hours to beat")])

    def test_a_game_with_no_length_is_not_offered_when_one_is_asked_for_and_is_otherwise(self):
        self.trending("game", "Mystery Game", {})

        self.assertEqual(self.offered("game", max_minutes=WEEKEND), [])
        self.assertEqual([title for title, _ in self.offered("game")], ["Mystery Game"])

    def test_a_book_is_held_to_its_pages_and_an_album_to_its_minutes(self):
        self.trending("book", "Doorstopper", {"details": {"number_of_pages": 900}})
        self.trending("book", "Slim Volume", {"details": {"number_of_pages": 150}})
        self.trending("music", "Long Player", {"runtime": 120})
        self.trending("music", "Quick Listen", {"runtime": 38})

        self.assertEqual(self.offered("book", max_minutes=300), [("Slim Volume", "about four hours to read")])
        self.assertEqual(self.offered("music", max_minutes=45), [("Quick Listen", "forty minutes long")])

    def test_a_length_on_the_record_holds_without_its_page(self):
        self.trending("book", "Doorstopper", {}, total_pages=900)
        self.trending("book", "Slim Volume", {}, total_pages=150)

        self.assertEqual([title for title, _ in self.offered("book", max_minutes=300)], ["Slim Volume"])

    def test_no_model_is_asked_without_a_length_or_for_what_a_film_does_by_itself(self):
        self.trending("game", "Weekend Gem", beat(6))
        self.movie("Short Film", minutes=80)

        self.offered("game")
        self.offered("movie", max_minutes=90)

        self.ask.assert_not_called()


def row_of(title, media_id, *, source="igdb", kind="game"):
    """Return a search row as the app's search gives it."""
    return {"ref": {"source": source, "media_type": kind, "media_id": media_id}, "title": title, "image": "https://example.com/c.jpg"}


class NamedTests(LengthTestCase):
    """Short titles the model names, confirmed by their provider, join the rest."""

    def name(self, *found):
        """Have the model name these, and their provider have them: (row, page).

        The provider finds them all by name at once (``bulk.find``); their pages are
        read afterwards, with the others', and are those a test put in ``pages``.
        """
        by_name = {row["title"]: (row, page) for row, page in found}
        self.ask.return_value = {"game": list(by_name)}
        for row, page in found:
            self.pages[row["ref"]["media_id"]] = page
        pages = [{**row["ref"], "title": row["title"], "image": row["image"], "details": page.get("details")} for row, page in found]
        self.by_name.side_effect = lambda kind, names: [page for page in pages if kind == page["media_type"] and page["title"] in names]

    def test_a_short_game_the_model_names_and_its_provider_confirms_is_offered_with_its_length(self):
        self.trending("game", "Endless Quest", beat(60))
        self.name((row_of("Short Gem", "900"), {**beat(4), "details": {"release_date": "March 3, 2024"}}))

        found = self.offered("game", max_minutes=WEEKEND)

        self.assertEqual(found, [("Short Gem", "about four hours to beat")])
        item = Item.objects.get(media_id="900", media_type="game")
        self.assertEqual((item.source, item.release_year), ("igdb", 2024))
        self.ask.assert_called_once_with({"game": "16 hours at most to finish"}, "", "")

    def test_a_named_title_its_provider_has_no_length_for_is_kept_for_the_model_named_it(self):
        self.name((row_of("Short Gem", "900"), {"details": {"release_date": "March 3, 2024"}}))

        self.assertEqual([title for title, _ in self.offered("game", max_minutes=WEEKEND)], ["Short Gem"])

    def test_a_named_title_its_provider_says_is_too_long_is_out(self):
        self.name((row_of("Not So Short", "900"), {**beat(40), "details": {"release_date": "March 3, 2024"}}))

        self.assertEqual(self.offered("game", max_minutes=WEEKEND), [])

    def test_a_name_the_provider_cannot_confirm_is_dropped_and_nothing_is_made_of_it(self):
        self.ask.return_value = {"game": ["Imaginary Game"]}
        self.trending("game", "Weekend Gem", beat(6))

        found = self.offered("game", max_minutes=WEEKEND)

        self.assertEqual(found, [("Weekend Gem", "about six hours to beat")])
        self.assertFalse(Item.objects.filter(title="Imaginary Game").exists())

    def test_a_model_that_fails_leaves_the_rest_of_the_suggestion_as_it_was(self):
        self.ask.side_effect = model_api.ModelError("down")
        self.trending("game", "Weekend Gem", beat(6))

        found = self.offered("game", max_minutes=WEEKEND)

        self.assertEqual(found, [("Weekend Gem", "about six hours to beat")])

    def test_a_model_that_is_late_leaves_the_rest_as_it_was_and_is_not_waited_for(self):
        release = threading.Event()
        self.addCleanup(release.set)
        self.ask.side_effect = lambda *_asked: (release.wait(5), {})[1]
        self.trending("game", "Weekend Gem", beat(6))

        with patch.object(picks, "NAMED_WAIT", 0.05):
            found = self.offered("game", max_minutes=WEEKEND)

        self.assertEqual(found, [("Weekend Gem", "about six hours to beat")])

    def test_a_title_already_in_their_diary_is_not_offered_again(self):
        played = Item.objects.create(source="igdb", media_type=MediaTypes.GAME.value, media_id="900", title="Short Gem", image="x")
        self.love(played)
        self.name((row_of("Short Gem", "900"), beat(4)))

        self.assertEqual(self.offered("game", max_minutes=WEEKEND), [])


def writing(*pieces, cut=False):
    """Return a model reply that comes in these pieces, and fails at the end if cut."""
    yield from ({"type": "text", "text": piece} for piece in pieces)
    if cut:
        raise model_api.ModelError("late")


class AskTests(SimpleTestCase):
    """The model's names are cleaned: the kinds asked, a few each, no repeats."""

    def reply(self, *pieces, cut=False, kind="game", limit="16 hours at most to finish"):
        """Make the model write this, and return what the names come to."""
        with patch.object(named.model_api, "stream", return_value=writing(*pieces, cut=cut)), patch.object(named.model_api, "warm_client"):
            return named.ask({kind: limit})

    def test_only_the_kinds_asked_for_are_kept_without_repeats_and_no_more_than_six(self):
        names = [f"Game {number}" for number in range(12)]
        body = json.dumps({"titles": {"game": ["Inside", "Inside", *names, 7], "book": ["Dune"]}})

        self.assertEqual(self.reply(body), {"game": ["Inside", *names[:5]]})

    def test_a_title_it_writes_as_longer_than_asked_for_or_of_no_known_length_is_out(self):
        body = json.dumps({"titles": {"book": ["Foster | 88", "Project Hail Mary | 476", "Black Rain | 0", "Orbital"]}})

        self.assertEqual(self.reply(body, kind="book", limit="200 pages at most"), {"book": ["Foster", "Orbital"]})

    def test_an_album_keeps_its_artist_and_a_number_in_a_name_is_no_length(self):
        body = json.dumps({"titles": {"music": ["Currents | Tame Impala", "Is This It | 311"]}})

        self.assertEqual(self.reply(body, kind="music", limit=""), {"music": ["Currents | Tame Impala", "Is This It | 311"]})

    def test_the_first_list_it_writes_is_taken_and_second_thoughts_are_not_waited_for(self):
        pieces = ('{"titles": {"game": ["Inside"]', "}}", "\n\nWait, a correction", '{"titles": {"game": ["Limbo"]}}')

        self.assertEqual(self.reply(*pieces, cut=True), {"game": ["Inside"]})

    def test_one_that_runs_out_of_time_has_named_the_titles_it_finished(self):
        self.assertEqual(self.reply('{"titles": {"game": ["Inside", "A Short Hike", "Oxenfree, the', cut=True), {"game": ["Inside", "A Short Hike"]})

    def test_a_reply_that_is_not_what_was_asked_for_names_none(self):
        self.assertEqual(self.reply("not json"), {})
        self.assertEqual(self.reply(json.dumps({"titles": "Inside"})), {})

    def test_a_model_that_fails_names_none(self):
        self.assertEqual(self.reply(cut=True), {})


class FindTests(SimpleTestCase):
    """A name is taken only when the app's search has a title of exactly that name."""

    def find(self, name, *rows, kind="music"):
        """Have the search give these (title, subtitle), and return the title found."""
        results = [{"ref": {"source": "apple_music", "media_type": kind, "media_id": str(place)}, "title": title, "subtitle": subtitle} for place, (title, subtitle) in enumerate(rows)]
        with patch.object(named.media_service, "search_all_media_steps", side_effect=lambda **_asked: (step for step in [{"results": results}])) as self.search:
            found = named.find(None, None, kind, name)
        return found and (found["title"], found["subtitle"])

    def test_an_album_is_looked_for_with_its_artist_and_is_theirs(self):
        found = self.find("Honey | Robyn", ("Honey", "Samara Joy · 2024 · Album"), ("Honey", "Robyn · 2018 · Single"), ("Honey", "Robyn · 2018 · Album"))

        self.assertEqual(found, ("Honey", "Robyn · 2018 · Album"))
        self.assertEqual(self.search.call_args.kwargs["query"], "Honey Robyn")

    def test_an_edition_of_an_album_is_the_album_and_another_name_is_not(self):
        self.assertIsNotNone(self.find("Heaven or Las Vegas | Cocteau Twins", ("Heaven or Las Vegas (Remastered)", "Cocteau Twins · 1990 · Album")))
        itself = ("Hounds of Love", "Kate Bush · 1985 · Album")
        self.assertEqual(self.find("Hounds of Love | Kate Bush", ("Hounds of Love (2018 Remaster)", "Kate Bush · 2018 · Album"), itself), itself)
        self.assertIsNone(self.find("Heaven | Cocteau Twins", ("Heaven or Las Vegas", "Cocteau Twins · 1990 · Album")))

    def test_a_film_is_found_by_its_own_name_alone(self):
        self.assertEqual(self.find("Past Lives", ("Past Lives Matter", None), ("Past Lives", None), kind="movie"), ("Past Lives", None))
