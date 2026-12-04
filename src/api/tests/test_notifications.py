"""The notifications page, its unseen count, the push switches, and like pushes."""

from unittest import mock

from django.contrib.auth import get_user_model
from django.test import override_settings
from rest_framework import status

from api.services import notifications
from api.tests.test_post_comments import PostTestCase, at
from api.tests.test_social_v1 import PUSH_KEY
from app.models import DiaryEntry, Item, MediaTypes, Sources
from lists.models import CustomList
from social.models import Block, Comment, Follow, Notification

PAGE = "/api/v1/me/notifications/"
UNSEEN = "/api/v1/me/notifications/unseen/"
SETTINGS = "/api/v1/me/notification-settings/"


class NotificationTestCase(PostTestCase):
    """Posts by ``owner``, and people to like, comment on and follow them."""

    def setUp(self):
        super().setUp()
        self.third = get_user_model().objects.create_user(username="third", password="strong-password-123")

    def page(self, user):
        return self.as_user(user).get(PAGE).data["results"]

    def texts(self, user):
        return [row["text"] for row in self.page(user)]

    def like(self, user, entry):
        return self.as_user(user).post(f"/api/v1/diary/{entry.id}/like/")

    def unlike(self, user, entry):
        return self.as_user(user).delete(f"/api/v1/diary/{entry.id}/like/")

    def comment(self, user, entry, body, parent=None):
        data = {"body": body, **({"parent_id": parent} if parent else {})}
        return self.as_user(user).post(f"/api/v1/diary/{entry.id}/comments/", data, format="json").data["id"]


class NotificationPageTests(NotificationTestCase):
    """What lands on the page, and what leaves it."""

    def test_likes_on_one_post_share_a_line_until_the_last_is_taken_back(self):
        entry = self.log()
        for user in (self.friend, self.stranger, self.third):
            self.like(user, entry)

        [row] = self.page(self.owner)
        self.assertEqual(row["text"], "third and 2 others liked your Past Lives log.")
        self.assertEqual(row["bold"], ["third", "Past Lives"])
        self.assertEqual(row["actor_count"], 3)
        self.assertEqual(row["route"], {"kind": "log", "id": entry.id})

        self.unlike(self.third, entry)
        self.assertEqual(self.texts(self.owner), ["stranger and friend liked your Past Lives log."])
        self.unlike(self.friend, entry)
        self.unlike(self.stranger, entry)
        self.assertEqual(self.page(self.owner), [])

    def test_your_own_likes_and_comments_tell_nobody(self):
        entry = self.log()

        self.like(self.owner, entry)
        self.comment(self.owner, entry, "My own log")

        self.assertFalse(Notification.objects.exists())

    def test_a_like_on_a_days_progress_opens_that_day(self):
        day = self.progress()
        self.as_user(self.friend).post(f"/api/v1/progress/{day.id}/like/")

        [row] = self.page(self.owner)
        self.assertEqual(row["text"], "friend liked your progress on Severance.")
        self.assertEqual(row["route"]["kind"], "progress")
        opened = self.as_user(self.owner).get(f"/api/v1/progress/{row['route']['id']}/")
        self.assertEqual(opened.status_code, status.HTTP_200_OK)

    def test_a_comment_tells_the_owner_and_a_reply_tells_who_it_answers(self):
        entry = self.log()
        first = self.comment(self.friend, entry, "Loved   the\nending")
        self.comment(self.owner, entry, "Same", parent=first)
        self.comment(self.stranger, entry, "Agreed", parent=first)

        self.assertEqual(
            self.texts(self.owner),
            [
                "stranger commented on your Past Lives log: “Agreed”",
                "friend commented on your Past Lives log: “Loved the ending”",
            ],
        )
        self.assertEqual(
            self.texts(self.friend),
            [
                "stranger replied to your comment on Past Lives: “Agreed”",
                "owner replied to your comment on Past Lives: “Same”",
            ],
        )

    def test_a_comment_on_a_list_opens_its_comments_and_a_like_only_the_list(self):
        custom_list = CustomList.objects.create(
            owner=self.owner,
            name="Quiet films",
            visibility=CustomList.Visibility.PUBLIC,
        )
        path = f"/api/v1/lists/{custom_list.id}/"
        self.as_user(self.friend).post(f"{path}like/")
        self.client.post(f"{path}comments/", {"body": "Where's Aftersun?"})

        comment, like = self.page(self.owner)

        self.assertEqual(comment["text"], "friend commented on your list Quiet films: “Where's Aftersun?”")
        self.assertEqual(comment["route"], {"kind": "list", "id": custom_list.id, "comments": True})
        self.assertEqual(like["route"], {"kind": "list", "id": custom_list.id})

    def test_a_reply_on_a_list_gone_private_stays_with_the_people_who_can_open_it(self):
        custom_list = CustomList.objects.create(
            owner=self.owner,
            name="Quiet films",
            visibility=CustomList.Visibility.PUBLIC,
        )
        path = f"/api/v1/lists/{custom_list.id}/comments/"
        comment = self.as_user(self.friend).post(path, {"body": "Where's Aftersun?"}).data
        custom_list.visibility = CustomList.Visibility.PRIVATE
        custom_list.save()

        with mock.patch("api.services.notifications.push.notify") as notify:
            self.as_user(self.owner).post(path, {"body": "Secret", "parent_id": comment["id"]})

        notify.assert_not_called()
        self.assertEqual(self.page(self.friend), [])
        custom_list.collaborators.add(self.friend)
        self.assertEqual(len(self.page(self.friend)), 1)

    def test_a_spoiler_log_keeps_comments_out_of_their_lines(self):
        entry = self.log(contains_spoilers=True)

        self.comment(self.friend, entry, "The twist!")

        self.assertEqual(self.texts(self.owner), ["friend commented on your Past Lives log."])

    def test_a_deleted_comment_leaves_the_page(self):
        entry = self.log()
        answered = self.comment(self.friend, entry, "Answered")
        self.comment(self.third, entry, "Answer", parent=answered)
        alone = self.comment(self.stranger, entry, "Alone")

        # One stays as "Comment deleted" above its reply; the other goes.
        self.as_user(self.friend).delete(f"/api/v1/comments/{answered}/")
        self.as_user(self.stranger).delete(f"/api/v1/comments/{alone}/")

        self.assertTrue(Comment.objects.filter(id=answered, is_deleted=True).exists())
        self.assertEqual(self.texts(self.owner), ["third commented on your Past Lives log: “Answer”"])

    def test_a_request_becomes_a_follow_when_accepted_and_goes_when_declined_or_withdrawn(self):
        self.make_private(self.owner)
        self.as_user(self.stranger).post("/api/v1/users/owner/follow/")
        [request_row] = self.page(self.owner)
        self.assertEqual(request_row["text"], "stranger wants to follow you.")
        self.assertEqual(request_row["route"], {"kind": "follow_requests"})

        request = Follow.objects.get(from_user=self.stranger)
        self.as_user(self.owner).post(f"/api/v1/follow-requests/{request.id}/accept/")
        self.assertEqual(self.texts(self.owner), ["stranger started following you."])
        self.assertEqual(self.texts(self.stranger), ["owner accepted your follow request."])

        self.as_user(self.third).post("/api/v1/users/owner/follow/")
        self.as_user(self.third).delete("/api/v1/users/owner/follow/")
        self.as_user(self.friend).delete("/api/v1/users/owner/follow/")
        self.as_user(self.friend).post("/api/v1/users/owner/follow/")
        declined = Follow.objects.get(from_user=self.friend)
        self.as_user(self.owner).post(f"/api/v1/follow-requests/{declined.id}/reject/")
        self.assertEqual(self.texts(self.owner), ["stranger started following you."])

    def test_a_deleted_log_takes_its_likes_off_the_page_and_the_count(self):
        entry = self.log()
        self.like(self.friend, entry)

        entry.delete()

        self.assertEqual(self.page(self.owner), [])
        self.assertEqual(self.as_user(self.owner).get(UNSEEN).data, {"count": 0})

    @override_settings(MUSIC_ENABLED=False)
    def test_the_count_leaves_out_a_line_the_page_cannot_draw(self):
        album = Item.objects.create(
            source=Sources.MUSICBRAINZ.value,
            media_type=MediaTypes.MUSIC.value,
            media_id="album-1",
            title="Blonde",
        )
        entry = DiaryEntry.objects.create(user=self.owner, item=album, consumed_at=at(24))
        self.like(self.friend, entry)
        self.assertTrue(Notification.objects.filter(recipient=self.owner, seen=False).exists())

        self.assertEqual(self.page(self.owner), [])
        self.assertEqual(self.as_user(self.owner).get(UNSEEN).data, {"count": 0})

    def test_someone_across_a_block_leaves_the_page_and_the_count(self):
        entry = self.log()
        self.like(self.stranger, entry)
        self.as_user(self.stranger).post("/api/v1/users/owner/follow/")

        Block.objects.create(blocker=self.owner, blocked=self.stranger)

        self.assertEqual(self.page(self.owner), [])
        self.assertEqual(self.as_user(self.owner).get(UNSEEN).data, {"count": 0})

    def test_opening_the_page_marks_everything_seen(self):
        entry = self.log()
        self.like(self.friend, entry)
        self.comment(self.friend, entry, "Hi")
        self.assertEqual(self.as_user(self.owner).get(UNSEEN).data, {"count": 2})

        self.assertEqual([row["seen"] for row in self.page(self.owner)], [False, False])
        self.as_user(self.owner).post(f"{PAGE}seen/")

        self.assertEqual(self.as_user(self.owner).get(UNSEEN).data, {"count": 0})
        self.assertEqual([row["seen"] for row in self.page(self.owner)], [True, True])

    def make_private(self, user):
        user.profile_private = True
        user.save(update_fields=["profile_private"])


class NotificationSettingsTests(NotificationTestCase):
    """The three push switches."""

    def test_switches_start_on_and_save_one_at_a_time(self):
        self.assertEqual(
            self.as_user(self.owner).get(SETTINGS).data,
            {"follows": True, "comments": True, "likes": True},
        )

        response = self.as_user(self.owner).patch(SETTINGS, {"likes": False}, format="json")

        self.assertEqual(response.data, {"follows": True, "comments": True, "likes": False})
        self.owner.refresh_from_db()
        self.assertFalse(self.owner.push_likes)

    @mock.patch("api.services.notifications.push.notify")
    def test_a_switch_stops_the_push_but_not_the_line(self, notify):
        self.owner.push_comments = False
        self.owner.save(update_fields=["push_comments"])
        entry = self.log()

        self.comment(self.friend, entry, "Hi")

        notify.assert_not_called()
        self.assertEqual(len(self.page(self.owner)), 1)


@override_settings(**PUSH_KEY)
@mock.patch("api.services.notifications.push.send", return_value=1)
@mock.patch("social.tasks.send_like_push.apply_async")
class LikePushTests(NotificationTestCase):
    """A like pushes a minute later, with every like since the last push."""

    def like_and_schedule(self, user, entry):
        with self.captureOnCommitCallbacks(execute=True):
            self.like(user, entry)

    def run_scheduled(self, schedule):
        for call in schedule.call_args_list:
            self.assertEqual(call.kwargs, {"countdown": notifications.LIKE_PUSH_DELAY})
            notifications.send_like_push(*call.args[0])
        schedule.reset_mock()

    def test_likes_in_the_same_minute_push_once_and_later_ones_push_on_their_own(self, schedule, send):
        entry = self.log()
        self.like_and_schedule(self.friend, entry)
        self.like_and_schedule(self.stranger, entry)

        self.run_scheduled(schedule)

        send.assert_called_once_with(
            self.owner.id,
            "stranger and friend liked your Past Lives log.",
            {"kind": "log", "id": entry.id},
        )
        send.reset_mock()
        self.like_and_schedule(self.third, entry)
        self.run_scheduled(schedule)
        send.assert_called_once_with(self.owner.id, "third liked your Past Lives log.", {"kind": "log", "id": entry.id})

    def test_a_like_taken_back_within_the_minute_sends_nothing(self, schedule, send):
        entry = self.log()
        self.like_and_schedule(self.friend, entry)
        self.unlike(self.friend, entry)

        self.run_scheduled(schedule)

        send.assert_not_called()

    def test_liking_the_same_post_again_pushes_nothing_new(self, schedule, send):
        entry = self.log()
        self.like_and_schedule(self.friend, entry)
        self.unlike(self.friend, entry)

        self.like_and_schedule(self.friend, entry)

        self.assertEqual(schedule.call_count, 1)

    def test_the_likes_switch_stops_the_push(self, schedule, send):
        self.owner.push_likes = False
        self.owner.save(update_fields=["push_likes"])
        entry = self.log()

        self.like_and_schedule(self.friend, entry)

        schedule.assert_not_called()

