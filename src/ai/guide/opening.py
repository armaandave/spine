"""The page the tab opens on: his first line and what they're in the middle of.

Everything here is read from the database and worded from a small hand-written set, so
the page is ready at once, also each time they choose another kind of title. It is a
turn with id 0 that is never saved.
"""

from datetime import timedelta

from django.apps import apps
from django.db.models import OuterRef, Subquery
from django.db.models.functions import Coalesce
from django.utils import timezone

from ai.guide import facts, presets, replies
from ai.models import Turn
from api.services.activity_list import TV_TYPES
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
FIRST_LINES = ("hey. what are we getting into", "oh hey. what's on your mind")
AWAY_LINES = ("been a while. what did i miss", "there you are. what have you been into")
LATE_LINES = ("still up? one more episode?", "it's late. one more?")
EVENING_LINES = ("evening. what are we watching", "hey. watching something tonight")
RETURN_LINES = ("welcome back. where'd you leave off", "morning. back to it?")
DONE_LINES = ("{name} is done. what's next", "so {name} is behind you now")
EPISODIC = (MediaTypes.TV.value, MediaTypes.ANIME.value)
# What he holds once they choose a kind, and what he says: of one title, then of more.
IN_THE_MIDDLE, PLANNED, KNOWN, NONE = "middle", "planned", "known", "none"
KIND_LINES = {
    IN_THE_MIDDLE: (("back to {name}?", "still on {name}?"), ("which one are we {do}ing", "back to one of these?")),
    PLANNED: (("you planned this one. {do} it?",), ("you planned these. {do} one?",)),
    KNOWN: (("you know this one. more like it?",), ("you know these. more like them?",)),
    NONE: (("no {kind} yet. what's one you love",),) * 2,
}
READ = (MediaTypes.BOOK.value, MediaTypes.MANGA.value, MediaTypes.COMIC.value)
PLAYED = (MediaTypes.GAME.value, MediaTypes.MUSIC.value)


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


def build(user, scene, chat, now=None, media_type=None):
    """Return the opening turn: id 0, his line, what they're in, three replies.

    With a kind chosen it is about that kind alone.
    """
    now = now or timezone.now()
    zone = user_calendar.calendar_tz(user)
    with timezone.override(zone):
        today, here = user_calendar.today(user), now.astimezone(zone)
        seed = f"{user.pk}{here.date()}"
        if media_type is None:
            why, items = IN_THE_MIDDLE, recent_in_progress(user, HELD_LIMIT)
            line = greeting(user, chat, now, hour=here.hour, in_progress=bool(items), seed=seed)
        else:
            why, items = held_of(user, media_type, today)
            line = kind_line(media_type, why, items, seed)
        return {
            "id": 0,
            "said": "",
            "line": line,
            "view": scene.titles_view([item.pk for item in items], dense=False) if items else None,
            "replies": replies_for(user, items, today=today, media_type=media_type, why=why),
            "state": Turn.ANSWERED,
            "media_type": media_type,
            "created_at": None,
        }


def greeting(user, chat, now, *, hour, in_progress, seed):
    """Return his first line of a visit: how long they were away, what they just did."""
    last_seen = last_visit(chat)
    away = None if last_seen is None else now - last_seen
    return line_for(hour=hour, away=away, finished=just_finished(user, now), in_progress=in_progress, seed=seed)


def held_of(user, media_type, today):
    """Return what he holds of a kind, and why: nothing only when they have none.

    What they're in the middle of, else what they planned that is out, else the last
    ones they added.
    """
    found = recent_in_progress(user, HELD_LIMIT, media_type=media_type)
    if found:
        return IN_THE_MIDDLE, found
    rows = apps.get_model("app", media_type).objects.filter(user=user).select_related("item").order_by("-created_at", "-pk")
    planned = rows.filter(status=Status.PLANNING.value).exclude(item__release_date__gt=today)
    for why, those in ((PLANNED, planned), (KNOWN, rows)):
        if found := [row.item for row in those[:HELD_LIMIT]]:
            return why, found
    return NONE, []


def kind_line(media_type, why, items, seed):
    """Return his line once they choose a kind, about what he holds of it."""
    one, more = KIND_LINES[why]
    line = presets.pick(one if len(items) == 1 else more, seed)
    name = short_name(items[0].shown_title) if items else ""
    do = "read" if media_type in READ else "play" if media_type in PLAYED else "watch"
    return line.format(name=name, do=do, kind=facts.PLURALS[media_type])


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
        (bool(finished) and gone >= BACK_AFTER, [line.format(name=finished) for line in DONE_LINES]),
        (late, LATE_LINES),
        (gone < BACK_AFTER, ("back already? what'd you get to",)),
        (hour >= EVENING_FROM, EVENING_LINES),
        (in_progress, RETURN_LINES),
    ]
    return presets.pick(next((lines for holds, lines in moments if holds), FIRST_LINES), seed)


def replies_for(user, items, *, today, media_type=None, why=IN_THE_MIDDLE):
    """Return up to three things they might say now, made from what they're in.

    Each has a few ways to say it, the best first, so the three still fit in a row.
    ``why`` is what he holds ``items`` for.
    """
    slots = []
    episodic = next((item for item in items if item.media_type in EPISODIC), None)
    if episodic is not None and why == IN_THE_MIDDLE:
        # "one more bear" reads wrong for "The Bear": a name with an article isn't said.
        name = next(iter(replies.names_of(episodic.shown_title)), "")
        named = f"one more {name}" if name and not replies.ARTICLE.match(name) else ""
        slots.append([named, "one more episode", "next episode"])
    slots.append(["pick for me", "pick one"])
    kind = media_type or MediaTypes.MOVIE.value
    kinds = TV_TYPES if kind == MediaTypes.TV.value else (kind,)
    this_year = facts.logged_since(user, today.replace(month=1, day=1)).filter(item__media_type__in=kinds).exists()
    # Asking what they planned is only of use when he doesn't hold it, and some may be.
    planning = ["what's planned", "my planning"] if why == IN_THE_MIDDLE else []
    slots.append([f"{facts.PLURALS[kind]} this year", *planning] if this_year else planning)
    return replies.as_replies(replies.choose([[text for text in slot if text] for slot in slots]))
