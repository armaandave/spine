"""AC-11: a progress save with a note is a row of its own.

Silent saves still share their day's row. A note can be changed, marked as a spoiler or
taken away afterwards, and its words never reach a notification when it's a spoiler.
"""

from datetime import date

from api.tests.test_activity_row_edits import FAMILIES, NOV_2, RowEditBase
from app import book_tracking, game_tracking, series_tracking
from app.models import Book, GameSession, MediaTypes
from social.models import (
    Comment,
    ContentLike,
    ProgressChange,
    ProgressPost,
    SocialAuditLog,
)

DAY = date(2025, 12, 20)
LATER = date(2025, 12, 27)
# The clock's day.
TODAY = date(2026, 10, 25)
BOOK = FAMILIES["book"]


class NoteBase(RowEditBase):
    """Saves with words, and the rows they make."""

    def write(self, family, item, value, note, day=DAY, **body):
        """Save a number with a note."""
        path = f"/api/v1/tracking/{item.source}/{item.media_type}/{item.media_id}/progress/"
        body = {**family.body(value, day), "note": note, **body}
        response = self.api(self.user).post(path, body, format="json")
        self.assertEqual(response.status_code, 200, response.content)

    def feed(self, item, viewer=None):
        """Return the title's progress rows on the friend's feed, newest first.

        Without the day it was started, which these titles have as a row of its own.
        """
        page = self.get("/api/v1/feed/", user=viewer or self.friend)
        return [
            row
            for row in page["results"]
            if row["type"] == "progress_updated"
            and row["media"]["ref"]["media_id"] == item.media_id
            and row["object"]["label"] != "Started"
        ]

    def said(self, item):
        """Return what the feed says, oldest first: [(amount, note)]."""
        return [(row["object"]["label"], row["object"]["note"]) for row in reversed(self.feed(item))]

    def noted(self, item, note):
        return next(row for row in self.feed(item) if row["object"]["note"] == note)

    def begun(self, family):
        item = self.title(family)
        self.begin(item)
        return item


class GroupingTests(NoteBase):
    """Which saves share a row, and which stand alone."""

    def test_silent_saves_share_the_day_and_each_note_stands_alone(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.save(family, item, 60, DAY)
                self.write(family, item, 120, "First thought")
                self.save(family, item, 180, DAY)
                self.write(family, item, 300, "Second thought")

                rows = self.feed(item)
                self.assertEqual({row["object"]["note"] for row in rows}, {"", "First thought", "Second thought"})
                amounts = {row["object"]["note"]: row["object"]["amount"] for row in rows}
                # The two silent hours (or 120 pages) are one row, as they always were.
                self.assertEqual(amounts, {"": 120, "First thought": 60, "Second thought": 120})
                self.assertEqual(len({row["object"]["id"] for row in rows}), 3)
                self.assertEqual(self.year(item, 2025), 300)

    def test_a_note_keeps_the_place_it_was_written_at(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 100, "Early")
        self.write(BOOK, item, 250, "Late")
        places = {row["object"]["note"]: row["object"]["place"] for row in self.feed(item)}
        self.assertEqual(places["Early"]["pages"], 100)
        self.assertEqual(places["Late"]["pages"], 250)

    def test_a_note_with_no_new_number_is_still_a_row(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.save(family, item, 60, NOV_2)
                self.write(family, item, 60, "Still thinking about it")
                row = self.noted(item, "Still thinking about it")
                self.assertEqual((row["consumed_at"], row["object"]["label"]), (str(DAY), None))
                self.assertEqual(row["object"]["summary"], "wrote a note")
                self.assertEqual(family.place(item), 60)
                self.assertEqual(self.year(item, 2025), 60)

    def test_a_note_sent_with_no_number_leaves_the_place_alone(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.save(family, item, 121, NOV_2)
                path = f"/api/v1/tracking/{item.source}/{item.media_type}/{item.media_id}/progress/"
                body = {"note": "Just words", "progressed_on": str(DAY)}
                if name == "book":
                    body["progress_type"] = "percentage"
                response = self.api(self.user).post(path, body, format="json")
                self.assertEqual(response.status_code, 200, response.content)
                self.assertEqual(self.noted(item, "Just words")["object"]["label"], None)
                self.assertEqual(family.place(item), 121)

    def test_a_save_needs_a_number_or_a_note(self):
        for name in ("book", "manga"):
            item = self.begun(FAMILIES[name])
            path = f"/api/v1/tracking/{item.source}/{item.media_type}/{item.media_id}/progress/"
            response = self.api(self.user).post(path, {"progress_type": "pages", "note": " "}, format="json")
            self.assertEqual(response.status_code, 400)

    def test_the_same_words_sent_twice_are_one_row(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.write(family, item, 60, "Sent twice")
                self.write(family, item, 60, "Sent twice")
                self.assertEqual(len(self.feed(item)), 1)

    def test_the_same_words_sent_again_can_add_the_spoiler_mark(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.write(family, item, 60, "He dies")
                self.write(family, item, 60, "He dies", contains_spoilers=True)
                [row] = self.feed(item)
                self.assertTrue(row["object"]["contains_spoilers"])

    def test_the_same_words_further_on_are_a_new_note(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "Wow")
        self.save(BOOK, item, 90, DAY)
        self.write(BOOK, item, 90, "Wow")
        places = [(row["object"]["note"], row["object"]["place"]["pages"]) for row in self.feed(item)]
        self.assertCountEqual(places, [("Wow", 60), ("", 90), ("Wow", 90)])

    def test_a_start_that_day_is_told_by_its_first_note(self):
        item = self.title(BOOK)
        self.begin(item, TODAY)
        self.write(BOOK, item, 20, "Good opening", TODAY)
        rows = self.get("/api/v1/feed/", user=self.friend)["results"]
        self.assertEqual([row["object"]["label"] for row in rows], ["20 pages"])

    def test_a_game_saving_both_numbers_is_one_row(self):
        item = self.begun(FAMILIES["game"])
        self.write(FAMILIES["game"], item, 120, "Halfway", percentage=50)
        [row] = self.feed(item)
        self.assertEqual((row["object"]["note"], row["object"]["amount"]), ("Halfway", 120))
        self.assertEqual(row["object"]["place"], {"minutes": 120, "percent": 50})

    def test_a_playthroughs_own_save_takes_a_note(self):
        item = self.begun(FAMILIES["game"])
        playthrough = GameSession.objects.get(related_game__item=item)
        path = f"/api/v1/tracking/{item.source}/game/{item.media_id}/playthroughs/{playthrough.pk}/"
        for body in ({"total_minutes": 60, "note": "With hours"}, {"note": "Only words"}):
            response = self.api(self.user).patch(path, {**body, "progressed_on": str(DAY)}, format="json")
            self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(self.said(item), [("1h", "With hours"), (None, "Only words")])

    def test_a_blank_note_is_a_silent_save(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "   ", contains_spoilers=True)
        self.save(BOOK, item, 90, DAY)
        [row] = self.feed(item)
        self.assertEqual((row["object"]["amount"], row["object"]["contains_spoilers"]), (90, False))

    def test_the_profile_list_sends_no_words_but_says_which_rows_have_a_note(self):
        item = self.begun(BOOK)
        self.save(BOOK, item, 20, DAY)
        self.write(BOOK, item, 60, "Not on the list")
        page = self.get("/api/v1/users/reader/activity/", {"view": "list"})
        self.assertEqual({row["object"]["note"] for row in page["results"]}, {""})
        told = {row["object"]["amount"]: row["object"]["has_note"] for row in page["results"]}
        self.assertEqual((told[20], told[40]), (False, True))


class EngagementTests(NoteBase):
    """A note's likes and comments are on what it said."""

    def test_two_rows_of_a_day_are_liked_apart(self):
        item = self.begun(BOOK)
        self.save(BOOK, item, 60, DAY)
        self.write(BOOK, item, 90, "Liked")
        self.like(self.noted(item, "Liked"))
        likes = {row["object"]["note"]: row["like_count"] for row in self.feed(item)}
        self.assertEqual(likes, {"": 0, "Liked": 1})
        self.assertTrue(self.noted(item, "Liked")["viewer"]["has_liked"])

    def test_a_notes_comments_stay_on_its_own_page(self):
        item = self.begun(BOOK)
        self.save(BOOK, item, 60, DAY)
        self.write(BOOK, item, 90, "He dies", contains_spoilers=True)
        rows = {row["object"]["note"]: f"/api/v1/progress/{row['object']['id']}/comments/" for row in self.feed(item)}
        for note, body in (("", "Nice pace"), ("He dies", "Not him!")):
            self.api(self.friend).post(rows[note], {"body": body}, format="json")
        read = {note: [row["body"] for row in self.get(path)["results"]] for note, path in rows.items()}
        self.assertEqual(read, {"": ["Nice pace"], "He dies": ["Not him!"]})

    def test_a_starts_likes_and_comments_go_to_the_note_that_tells_it(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.title(family)
                self.begin(item, TODAY)
                [start] = [
                    row
                    for row in self.get("/api/v1/feed/", user=self.friend)["results"]
                    if row["media"]["ref"]["media_id"] == item.media_id
                ]
                self.like(start)
                path = f"/api/v1/progress/{start['object']['id']}/comments/"
                self.api(self.friend).post(path, {"body": "Enjoy"}, format="json")
                self.write(family, item, 20, "Good opening", TODAY)
                [row] = self.feed(item)
                self.assertEqual((row["like_count"], row["comment_count"]), (1, 1))
                # What comes later that day is another row, and takes none of them.
                self.save(family, item, 30, TODAY)
                self.assertEqual(self.noted(item, "Good opening")["like_count"], 1)

    def test_a_comment_on_a_spoiler_is_told_without_its_words(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "He dies", contains_spoilers=True)
        self.write(BOOK, item, 90, "Lovely prose")
        for note in ("He dies", "Lovely prose"):
            row = self.noted(item, note)
            path = f"/api/v1/progress/{row['object']['id']}/comments/"
            self.api(self.friend).post(path, {"body": f"About: {note}"}, format="json")

        lines = {row["route"]["id"]: row["text"] for row in self.get("/api/v1/me/notifications/")["results"]}
        hidden = lines[self.noted(item, "He dies")["object"]["id"]]
        self.assertEqual(hidden, f"friend commented on your progress on {item.title}.")
        self.assertIn("Lovely prose", lines[self.noted(item, "Lovely prose")["object"]["id"]])

    def test_deleting_the_read_leaves_no_likes_behind(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "Liked")
        self.like(self.noted(item, "Liked"))
        book_tracking.delete_journey(self.user, item, Book.objects.get(item=item).current_session_id)
        self.assertFalse(ProgressPost.objects.exists())
        self.assertFalse(ContentLike.objects.exists())


class EditTests(NoteBase):
    """What the owner can change afterwards, and what stays."""

    def patch(self, row, viewer=None, **body):
        return self.page(row, viewer=viewer, method="patch", **body)

    def test_the_owner_changes_the_words_and_the_mark(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "Frist")
        row = self.noted(item, "Frist")
        viewer = self.page(row).json()["viewer"]
        self.assertEqual((viewer["can_edit_note"], viewer["can_delete_note"]), (True, True))
        self.assertEqual(self.patch(row, note="First", contains_spoilers=True).status_code, 200)
        [changed] = self.feed(item)
        self.assertEqual(changed["object"]["id"], row["object"]["id"])
        self.assertEqual(
            (changed["object"]["note"], changed["object"]["contains_spoilers"], changed["object"]["amount"]),
            ("First", True, 60),
        )
        self.assertEqual(self.patch(row, contains_spoilers=False).status_code, 200)
        self.assertFalse(self.feed(item)[0]["object"]["contains_spoilers"])

    def test_the_newest_notes_number_moves_the_place(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.save(family, item, 60, NOV_2)
                self.write(family, item, 120, "Typed wrong")
                row = self.noted(item, "Typed wrong")
                self.assertEqual(self.page(row).json()["viewer"]["edit"]["mode"], "number")
                self.assertEqual(self.patch(row, value=-1).status_code, 400)
                self.assertEqual(self.patch(row, value=100, note="Typed right").status_code, 200)
                self.assertEqual(family.place(item), 100)
                self.assertEqual(self.noted(item, "Typed right")["object"]["amount"], 40)
                # The next save counts from the fixed number.
                self.save(family, item, 150, LATER)
                self.assertEqual(self.told(item), {str(NOV_2): 60, str(DAY): 40, str(LATER): 50})

    def test_a_number_can_be_fixed_with_a_later_row_that_day(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.save(family, item, 210, DAY)
                self.write(family, item, 220, "After")
                [silent] = [row for row in self.feed(item) if not row["object"]["note"]]
                edit = self.page(silent).json()["viewer"]["edit"]
                self.assertEqual((edit["mode"], edit["min"], edit["max"]), ("number", 0, 220))
                self.assertEqual(self.patch(silent, value=120).status_code, 200)
                amounts = {row["object"]["note"]: row["object"]["amount"] for row in self.feed(item)}
                self.assertEqual((amounts, family.place(item)), ({"": 120, "After": 100}, 220))

    def test_a_bad_number_changes_no_words(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "Kept")
        self.assertEqual(self.patch(self.noted(item, "Kept"), value=999, note="Lost").status_code, 400)
        self.assertEqual(self.said(item), [("60 pages", "Kept")])

    def test_a_note_taken_away_leaves_its_progress_in_the_days_row(self):
        item = self.begun(BOOK)
        self.save(BOOK, item, 60, DAY)
        self.write(BOOK, item, 90, "Gone")
        row = self.noted(item, "Gone")
        self.like(row)
        self.api(self.friend).post(f"/api/v1/progress/{row['object']['id']}/comments/", {"body": "Hm"}, format="json")
        self.assertEqual(self.patch(row, note="").status_code, 200)
        [left] = self.feed(item)
        self.assertEqual((left["object"]["amount"], left["object"]["note"], left["like_count"]), (90, "", 0))
        self.assertFalse(ContentLike.objects.exists())
        self.assertFalse(Comment.objects.exists())

    def test_a_note_alone_taken_away_leaves_nothing(self):
        item = self.begun(BOOK)
        self.save(BOOK, item, 60, NOV_2)
        self.write(BOOK, item, 60, "Only words")
        self.assertEqual(self.patch(self.noted(item, "Only words"), note="").status_code, 204)
        self.assertEqual(self.said(item), [("60 pages", "")])

    def test_the_newest_note_can_go_with_its_progress(self):
        for name, family in FAMILIES.items():
            with self.subTest(name):
                item = self.begun(family)
                self.save(family, item, 60, DAY)
                self.write(family, item, 90, "Take it all back")
                self.assertEqual(self.page(self.noted(item, "Take it all back"), method="delete").status_code, 204)
                self.assertEqual(family.place(item), 60)
                self.assertEqual(self.told(item), {str(DAY): 60})

    def test_words_outlive_the_read(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "Before the end")
        book_tracking.complete(self.user, item, completion_date=date(2025, 12, 28))
        row = self.noted(item, "Before the end")
        viewer = self.page(row).json()["viewer"]
        self.assertEqual((viewer["can_edit"], viewer["can_delete"], viewer["can_edit_note"]), (False, False, True))
        self.assertEqual(self.patch(row, note="Changed later").status_code, 200)
        self.assertEqual(self.noted(item, "Changed later")["object"]["amount"], 60)

    def test_who_may(self):
        item = self.begun(BOOK)
        self.write(BOOK, item, 60, "Mine")
        row = self.noted(item, "Mine")
        for viewer in (self.friend, self.stranger):
            self.assertEqual(self.patch(row, viewer=viewer, note="Yours").status_code, 403)
            self.assertEqual(self.patch(row, viewer=viewer, note="").status_code, 403)
        # An admin can take a note away, but not put words in someone's mouth.
        self.assertEqual(self.patch(row, viewer=self.admin, note="Ours").status_code, 403)
        self.assertEqual(self.said(item), [("60 pages", "Mine")])
        self.assertEqual(self.patch(row, viewer=self.admin, note="").status_code, 200)
        self.assertEqual(self.said(item), [("60 pages", "")])
        audit = SocialAuditLog.objects.get(action="progress_note_delete")
        self.assertEqual((audit.actor, audit.target_user), (self.admin, self.user))

    def test_a_silent_row_has_no_note_to_change(self):
        item = self.begun(BOOK)
        self.save(BOOK, item, 60, DAY)
        [row] = self.feed(item)
        self.assertEqual(self.patch(row, note="Added later").status_code, 400)
        self.assertEqual(self.patch(row).status_code, 400)


class WriterTests(NoteBase):
    """The services the API and the AI both save through."""

    def test_each_writer_keeps_the_words_on_its_change(self):
        book, manga, game = (self.begun(FAMILIES[name]) for name in ("book", "manga", "game"))
        words = {"note": "Words", "contains_spoilers": True}
        book_tracking.update_progress(self.user, book, progress_type="pages", value=10, **words)
        series_tracking.update_progress(self.user, manga, value=10, **words)
        game_tracking.update_progress(self.user, game, total_minutes=10, **words)
        changes = ProgressChange.objects.filter(note="Words", contains_spoilers=True)
        self.assertEqual(
            set(changes.values_list("item__media_type", flat=True)),
            {MediaTypes.BOOK.value, MediaTypes.MANGA.value, MediaTypes.GAME.value},
        )
