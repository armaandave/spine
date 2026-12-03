"""The page the tab opens on: his first line and what they're in the middle of.

Everything here is read from the database and worded from a small hand-written set, so
the page is ready at once. It is a turn with id 0 that is never saved.
"""

from datetime import timedelta

from django.apps import apps
from django.db.models import OuterRef, Subquery
from django.db.models.functions import Coalesce
from django.utils import timezone

from ai.guide import presets, replies
from ai.models import Turn
from app import user_calendar
from app.models import DiaryEntry, MediaTypes, Status
from social.models import ProgressChange

# The kinds of title that have a middle, and so can be in the middle of.
PROGRESS_TYPES = (
    MediaTypes.TV.value,
    MediaTypes.ANIME.value,
    MediaTypes.BOOK.value,
    MediaTypes.GAME.value,
    MediaTypes.MANGA.value,
    MediaTypes.COMIC.value,
)
HELD_LIMIT = 4
# A new visit starts after this long away; a long absence after this much.
BACK_AFTER = timedelta(hours=4)
AWAY_AFTER = timedelta(days=7)
JUST_FINISHED = timedelta(hours=20)
EVENING_FROM = 17
LATE_FROM = 23
LATE_UNTIL = 4
NAME_LIMIT = 28
FIRST_LINES = ("hey. what are we getting into", "oh hey. whats on your mind")
AWAY_LINES = ("been a while. what did i miss", "there you are. what have you been into")
LATE_LINES = ("still up? one more episode?", "its late. one more?")
EVENING_LINES = ("evening. what are we watching", "hey. watching something tonight")
RETURN_LINES = ("welcome back. where'd you leave off", "morning. back to it?")
EPISODIC = (MediaTypes.TV.value, MediaTypes.ANIME.value)


def recent_in_progress(user, limit, *, media_type=None):
    """Return the stored titles they're in the middle of, the one they moved last first.

    This is Home's In progress order: a show or an anime by its last activity, the rest
    by when their progress last changed, with a show that is caught up left out.
    """
    enabled = set(user.get_enabled_media_types())
    kinds = [media_type] if media_type else [kind for kind in PROGRESS_TYPES if kind in enabled]
    found = []
    for kind in kinds:
        if kind not in PROGRESS_TYPES:
            continue
        rows = apps.get_model("app", kind).objects.filter(user=user, status=Status.IN_PROGRESS.value)
        if kind == MediaTypes.TV.value:
            rows = rows.filter(legacy_pending=False, caught_up=False, up_next_season__isnull=False)
            moved = Coalesce("last_activity_at", "created_at")
        elif kind == MediaTypes.ANIME.value:
            rows = rows.filter(caught_up=False, up_next_episode__isnull=False)
            moved = Coalesce("last_activity_at", "created_at")
        else:
            last = ProgressChange.objects.filter(actor=OuterRef("user"), item=OuterRef("item"))
            moved = Coalesce(Subquery(last.order_by("-created_at").values("created_at")[:1]), "created_at")
        found += rows.annotate(moved=moved).select_related("item").order_by("-moved")[:limit]
    found.sort(key=lambda row: row.moved, reverse=True)
    return [row.item for row in found[:limit]]


def short_name(title):
    """Return a title as he'd say it: lowercase, without its subtitle or its year."""
    name = title.lower()
    for mark in (":", " - ", " ("):
        name = name.split(mark)[0]
    name = name.strip()
    return name if len(name) <= NAME_LIMIT else name[:NAME_LIMIT].rsplit(" ", 1)[0]


def build(user, scene, chat, now=None):
    """Return the opening turn: id 0, his line, what they're in, three replies."""
    now = now or timezone.now()
    zone = user_calendar.calendar_tz(user)
    with timezone.override(zone):
        return opening_turn(user, scene, chat, now, zone)


def opening_turn(user, scene, chat, now, zone):
    """Return the opening turn, read with the person's own calendar."""
    items = recent_in_progress(user, HELD_LIMIT)
    view = scene.titles_view([item.pk for item in items], dense=False) if items else None
    last_seen = last_visit(chat)
    finished = just_finished(user, now)
    line = line_for(
        hour=now.astimezone(zone).hour,
        away=None if last_seen is None else now - last_seen,
        finished=finished,
        in_progress=bool(items),
        seed=f"{user.pk}{now.astimezone(zone).date()}",
    )
    return {
        "id": 0,
        "said": "",
        "line": line,
        "view": view,
        "replies": replies_for(user, items, hour=now.astimezone(zone).hour, today=user_calendar.today(user)),
        "state": Turn.ANSWERED,
        "media_type": None,
        "created_at": None,
    }


def last_visit(chat):
    """Return when they last talked to him, or None when they never have."""
    if chat is None:
        return None
    return chat.turns.filter(done=True).order_by("-pk").values_list("created_at", flat=True).first()


def just_finished(user, now):
    """Return the name of what they logged in the last day, or None."""
    logs = DiaryEntry.objects.filter(user=user, created_at__gte=now - JUST_FINISHED)
    entry = logs.select_related("item").order_by("-created_at").first()
    return short_name(entry.item.shown_title) if entry is not None else None


def line_for(*, hour, away, finished, in_progress, seed):
    """Return the opening line that fits the moment: time away, what they just did."""
    known = away is not None
    gone = away if known else timedelta(0)
    late = hour >= LATE_FROM or hour < LATE_UNTIL
    moments = [
        (not known, FIRST_LINES),
        (gone >= AWAY_AFTER, AWAY_LINES),
        (bool(finished) and gone >= BACK_AFTER, (f"{finished} is done. whats next", f"so {finished} is behind you now")),
        (late, LATE_LINES),
        (gone < BACK_AFTER, ("back already? what'd you get to",)),
        (hour >= EVENING_FROM, EVENING_LINES),
        (in_progress, RETURN_LINES),
    ]
    return presets.pick(next((lines for holds, lines in moments if holds), FIRST_LINES), seed)


def replies_for(user, items, *, hour, today):
    """Return up to three things they might say now, made from what they're in.

    Each has a few ways to say it, the best first, so the three still fit in a row.
    """
    slots = []
    episodic = next((item for item in items if item.media_type in EPISODIC), None)
    if episodic is not None:
        # "one more bear" reads wrong for "The Bear": a name with an article isn't said.
        name = next(iter(replies.names_of(episodic.shown_title)), "")
        named = f"one more {name}" if name and not replies.ARTICLE.match(name) else ""
        slots.append([named, "one more episode", "next episode"])
    slots.append(["pick me something", "pick for me"])
    films = DiaryEntry.objects.filter(user=user, item__media_type=MediaTypes.MOVIE.value)
    this_year = films.filter(consumed_at__year=today.year).exists()
    slots.append(["films this year", "whats planned", "my planning"] if this_year else ["whats planned", "my planning"])
    return replies.as_replies(replies.choose([[text for text in slot if text] for slot in slots]))
