import time
from unittest.mock import patch

import requests
from django.core.cache import cache
from django.test import TestCase

from app.providers import mdblist, tmdb


def _person(movie_cast=(), movie_crew=(), tv_cast=()):
    return {
        "name": "Someone",
        "movie_credits": {"cast": list(movie_cast), "crew": list(movie_crew)},
        "tv_credits": {"cast": list(tv_cast), "crew": []},
    }


def _film(tmdb_id, title, *, billing=0, vote_count=1000):
    return {"id": tmdb_id, "title": title, "character": "Someone", "order": billing, "vote_count": vote_count}


def _show(tmdb_id, title, *, episodes, vote_count=100):
    return {"id": tmdb_id, "name": title, "character": "Someone", "episode_count": episodes, "vote_count": vote_count}


def _tmdb_reply(person):
    def reply(_provider, _method, url, **_kwargs):
        return person if "/person/" in url else {"genres": []}

    return reply


def _audience(counts_by_type):
    def reply(media_type, ids, **_kwargs):
        counts = counts_by_type.get(media_type, {})
        return {tmdb_id: counts[tmdb_id] for tmdb_id in ids if tmdb_id in counts}

    return reply


class PersonCreditRankTests(TestCase):
    def setUp(self):
        cache.clear()

    def titles(self, person_id):
        return [credit["title"] for credit in tmdb.person_page(person_id)["credits"]]

    @patch("app.providers.tmdb.mdblist.get_audience")
    @patch("app.providers.tmdb.services.api_request")
    def test_films_rank_by_imdb_and_letterboxd_together(self, api_request, get_audience):
        api_request.side_effect = _tmdb_reply(_person(movie_cast=[
            _film(1, "Older Film", vote_count=4912),
            _film(2, "Newer Film", vote_count=4607),
            _film(3, "Unknown to MDBList", vote_count=9000),
        ]))
        get_audience.side_effect = _audience({"movie": {
            "1": {"imdb": 272_762, "letterboxd": 252_117, "episodes": 0},
            "2": {"imdb": 460_982, "letterboxd": 2_952_257, "episodes": 0},
        }})

        # Titles MDBList has no count for come after the rest.
        self.assertEqual(self.titles("1"), ["Newer Film", "Older Film", "Unknown to MDBList"])

    @patch("app.providers.tmdb.mdblist.get_audience")
    @patch("app.providers.tmdb.services.api_request")
    def test_small_parts_count_less(self, api_request, get_audience):
        produced = _film(4, "Produced Cameo", billing=25)
        api_request.side_effect = _tmdb_reply(_person(
            movie_cast=[_film(1, "Lead"), _film(2, "Cameo", billing=19), produced],
            # A crew job on the same film counts fully.
            movie_crew=[{"id": 4, "title": "Produced Cameo", "job": "Producer", "department": "Production"}],
            tv_cast=[_show(10, "Own Show", episodes=60), _show(11, "Guest Spot", episodes=1)],
        ))
        get_audience.side_effect = _audience({
            "movie": {
                "1": {"imdb": 100_000, "letterboxd": 100_000, "episodes": 0},
                "2": {"imdb": 400_000, "letterboxd": 400_000, "episodes": 0},
                "4": {"imdb": 90_000, "letterboxd": 90_000, "episodes": 0},
            },
            # A show's IMDb count counts three times, by their share of its aired episodes.
            "tv": {
                "10": {"imdb": 50_000, "letterboxd": None, "episodes": 62},
                "11": {"imdb": 600_000, "letterboxd": None, "episodes": 200},
            },
        })

        self.assertEqual(
            self.titles("1"),
            ["Own Show", "Lead", "Produced Cameo", "Cameo", "Guest Spot"],
        )

    @patch("app.providers.tmdb.cache")
    @patch("app.providers.tmdb.mdblist.get_audience")
    @patch("app.providers.tmdb.services.api_request")
    def test_without_mdblist_the_order_is_tmdb_votes_and_is_kept_briefly(self, api_request, get_audience, cache_mock):
        cache_mock.get.return_value = None
        api_request.side_effect = _tmdb_reply(_person(movie_cast=[
            _film(1, "Lead", vote_count=5000),
            _film(2, "Cameo", billing=30, vote_count=8000),
            _film(3, "Smaller Lead", vote_count=3000),
        ]))
        get_audience.side_effect = requests.exceptions.ConnectionError

        data = tmdb.person_page("1")

        self.assertEqual([credit["title"] for credit in data["credits"]], ["Lead", "Smaller Lead", "Cameo"])
        cache_mock.set.assert_any_call("tmdb_person_1_v10", data, tmdb.PERSON_UNRANKED_CACHE_SECONDS)


class MDBListAudienceTests(TestCase):
    @patch("app.providers.mdblist.services.api_request")
    def test_reads_votes_and_aired_episodes_two_hundred_titles_a_request(self, api_request):
        api_request.side_effect = [
            [
                {
                    "ids": {"tmdb": 1},
                    "ratings": [{"source": "imdb", "votes": 18_187}, {"source": "letterboxd", "votes": None}],
                    "seasons": [
                        {"season_number": 0, "episode_count": 3, "air_date": "2006-02-07T00:00:00.000Z"},
                        {"season_number": 1, "episode_count": 22, "air_date": "1985-09-24T00:00:00.000Z"},
                        {"season_number": 2, "episode_count": 8, "air_date": "2099-01-01T00:00:00.000Z"},
                        {"season_number": 3, "episode_count": 8, "air_date": None},
                    ],
                },
                {"ids": {"tmdb": None}, "ratings": []},
            ],
            [{"ids": {"tmdb": 201}, "ratings": [{"source": "imdb", "votes": 5}]}],
        ]

        audience = mdblist.get_audience("tv", range(1, 202))

        self.assertEqual(audience, {
            "1": {"imdb": 18_187, "letterboxd": None, "episodes": 22},
            "201": {"imdb": 5, "letterboxd": None, "episodes": 0},
        })
        first, second = api_request.call_args_list
        self.assertEqual(first.args[:2], ("mdblist", "POST"))
        self.assertIn("/tmdb/show?apikey=", first.args[2])
        self.assertEqual(len(first.kwargs["params"]["ids"]), 200)
        self.assertEqual(second.kwargs["params"]["ids"], ["201"])
        self.assertFalse(first.kwargs["retry_rate_limits"])

    @patch("app.providers.mdblist.services.api_request")
    def test_gives_up_once_the_shared_deadline_has_passed(self, api_request):
        with self.assertRaises(TimeoutError):
            mdblist.get_audience("movie", ["1"], deadline=time.monotonic() - 1)
        api_request.assert_not_called()
