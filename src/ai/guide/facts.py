"""Facts worked out from the person's own data, for his voice to pick one from.

A flat line ("a lot of good stuff waiting") says nothing; a true, specific one does
("sixteen deep, cure's been there longest"). Each function here returns a few plain
sentences, every one true from the database, and the voice may use one when it fits.
They are all it knows of the diary besides the notes, so nothing here is guessed, and
nothing calls a provider.
"""

from datetime import date
from decimal import Decimal

from django.apps import apps
from django.db.models import Count, Max

from api.services import activity_rows, filters
from app.models import DiaryEntry, Item, ItemCredit, MediaSeriesItem

# Most facts handed to the voice for one thing: he picks one, so a few are plenty.
MOST = 4
# A person with this many titles in a grid (and a fifth of it) is worth naming.
MANY_BY_ONE = 3
MAKER_ROLES = ("director", "creator", "author", "artist")
PLURALS = {
    "movie": "films",
    "tv": "shows",
    "anime": "anime",
    "game": "games",
    "book": "books",
    "manga": "manga",
    "comic": "comics",
    "music": "albums",
}


def stars_of(rating):
    """Say a stored rating (0 to 10) as stars: "4.5" or "4"."""
    stars = Decimal(rating) / 2
    return f"{stars:.1f}".removesuffix(".0")


def when(moment, today, zone):
    """Say how long ago a log was, in a few lowercase words."""
    return since(activity_rows.log_day(moment, zone), today)


def since(day, today):
    """Say how long ago a day was, in a few lowercase words."""
    days = (today - day).days
    if days < 1:
        return "today"
    if days == 1:
        return "yesterday"
    if days < 8:
        return "earlier this week"
    if days < 32:
        return "a few weeks ago"
    return f"in {month_of(day, today)}"


def month_of(day, today):
    """Name the month of a day, with its year when it is a year or more back."""
    month = f"{day:%B}".lower()
    return month if (today - day).days < 330 else f"{month} {day.year}"


def name_of(item):
    """Return a title's name as the voice says it."""
    return (item.display_title or item.title).lower()


def how_far(standing):
    """Say how far a title's bar is in words: "11 of 13 issues", "40%", "14h"."""
    unit, to, total = standing["unit"], standing["to"], standing["total"]
    if unit == "percent":
        return f"{to}%"
    if unit == "minutes":
        return standing["where"]
    return f"{to} of {total} {unit}" if total else f"{to} {unit}"


def which(item, standing=None, season=None):
    """Say which title of its name this is, and how far into it they are now.

    A name alone can be a film, a show and a comic at once, and he would ask which. A
    show's bar is of the season they are in.
    """
    kind = PLURALS.get(item.media_type, "titles").removesuffix("s")
    said = f"{name_of(item)} is the {f'{item.release_year} ' if item.release_year else ''}{kind}"
    return f"{said}, and they're {how_far(standing)} {f'into season {season}' if season else 'in'} now." if standing else f"{said}."


def logged_since(user, day):
    """Return their logs from a day on, by the log's own day; all of them for None."""
    return DiaryEntry.objects.filter(filters.log_day_range_q(user, day), user=user)


def latest_ratings(user, media_type, *, exclude=None, since=None):
    """Return {Item: rating} for the titles of a kind they rated, by the newest log."""
    logs = logged_since(user, since).filter(item__media_type=media_type, rating__isnull=False)
    if exclude is not None:
        logs = logs.exclude(item=exclude)
    latest = {}
    for log in logs.select_related("item").order_by("consumed_at"):
        latest[log.item] = log.rating
    return latest


def about_logs(user, item, today, zone):
    """Say how many times they've logged a title, and when they last did."""
    logs = DiaryEntry.objects.filter(user=user, item=item)
    count = logs.count()
    if not count:
        return []
    last = logs.aggregate(last=Max("consumed_at"))["last"]
    times = "once" if count == 1 else "twice" if count == 2 else f"{count} times"
    return [f"they've logged it {times} before, most recently {when(last, today, zone)}."]


def about_series(user, item):
    """Say what they gave the other titles of its series, before and after it."""
    found = []
    mine = MediaSeriesItem.objects.filter(item=item).first()
    if mine is None:
        return found
    others = MediaSeriesItem.objects.filter(series_id=mine.series_id).exclude(item=item).select_related("item")
    for other in others:
        rating = DiaryEntry.objects.filter(user=user, item=other.item, rating__isnull=False).order_by("-consumed_at").first()
        if rating is None:
            continue
        before = (other.position or 0) < (mine.position or 0)
        found.append(f"they gave {name_of(other.item)} ({'the one before it' if before else 'the one after it'}) {stars_of(rating.rating)} stars.")
    return found[:2]


def about_ranking(user, item, rating, today):
    """Say who a new rating puts a title above among what they logged this year."""
    year = latest_ratings(user, item.media_type, exclude=item, since=today.replace(month=1, day=1))
    pool, scope = (year, " this year") if len(year) >= 8 else (latest_ratings(user, item.media_type, exclude=item), "")
    if len(pool) < 8:
        return []
    kind = PLURALS.get(item.media_type, "titles")
    if all(value < rating for value in pool.values()):
        return [f"that rating makes it their top rated of the {kind}{scope}."]
    below = sorted((value, other.pk, other) for other, value in pool.items() if value < rating)
    if not below:
        return []
    value, _, other = below[-1]
    return [f"that puts it above {name_of(other)} ({stars_of(value)} stars) on their top rated {kind}{scope}."]


def for_log(user, item, rating, today, zone):
    """Return the facts for a log about to be saved: first time or not, and more."""
    if item is None:
        return []
    facts = about_logs(user, item, today, zone) or ["it's the first time they've logged it."]
    facts += about_series(user, item)
    if rating is not None:
        facts += about_ranking(user, item, Decimal(str(rating)) * 2, today)
    return facts[:MOST]


def for_title(user, item, today, zone):
    """Return the facts for a title they asked about: how often they logged it, more."""
    if item is None:
        return []
    facts = about_logs(user, item, today, zone)
    facts += about_series(user, item)
    makers = list(ItemCredit.objects.filter(item=item, role__in=MAKER_ROLES).order_by("order")[:1])
    if makers:
        facts.append(f"it's by {makers[0].name.lower()}.")
    return facts[:MOST]


def about_shelf(user, items, zone, today):
    """Say which of these has waited longest on their planning, and since when."""
    oldest = None
    for kind in {item.media_type for item in items}:
        model = apps.get_model("app", kind)
        for media in model.objects.filter(user=user, status="Planning", item__in=items).select_related("item"):
            if oldest is None or media.created_at < oldest.created_at:
                oldest = media
    if oldest is None:
        return []
    day = oldest.created_at.astimezone(zone).date()
    since = "last week" if (today - day).days < 32 else month_of(day, today)
    return [f"{name_of(oldest.item)} has waited longest on their planning, since {since}."]


def about_makers(items):
    """Say who made the most of these titles, when it is three or more of them."""
    top = (
        ItemCredit.objects.filter(item__in=items, role__in=MAKER_ROLES)
        .values("name")
        .annotate(total=Count("item", distinct=True))
        .order_by("-total")
        .first()
    )
    if top is None or top["total"] < MANY_BY_ONE or top["total"] * 5 < len(items):
        return []
    return [f"{top['total']} of them are by {top['name'].lower()}."]


def about_recent(user, items, today, total):
    """Say how many of these they logged since the month before last began."""
    if total < 10:
        return []
    year, month = today.year, today.month - 2
    if month < 1:
        year, month = year - 1, month + 12
    start = today.replace(year=year, month=month, day=1)
    since = logged_since(user, start).filter(item__in=items).values("item").distinct().count()
    if not since or since == total:
        return []
    return [f"{since} of them since {start:%B}.".lower()]


def for_titles(user, ids, total, today, zone):
    """Return the facts for a grid or wall: its oldest, its maker, how recent."""
    items = list(Item.objects.filter(pk__in=ids))
    if not items:
        return []
    facts = about_shelf(user, items, zone, today) + about_makers(items) + about_recent(user, items, today, total)
    return facts[:MOST]


# How many days back "lately" reaches, and the rating that is loved (stored out of ten).
LOVED_SINCE = 90
LOVED_AT = 9


def time_of_day(hour):
    """Say the hour the way a person would: "late at night", "the morning"."""
    if hour >= 22 or hour < 5:
        return "late at night"
    if hour < 12:
        return "the morning"
    return "the afternoon" if hour < 18 else "the evening"


def glance(user, today, zone, moment, seed=0):
    """Return a few true things about their diary and the hour, for small talk.

    Small talk reads no diary, so he knows only these: the hour, and one of their latest
    log, the title they came back to most, what they loved lately and how long they've
    been logging (``seed`` turns which; every third time none). Each is true from the
    database and none is praise: one is few enough that he doesn't lean on them.
    """
    found = [f"it's {time_of_day(moment.astimezone(zone).hour)} for them."]
    logs = DiaryEntry.objects.filter(user=user).exclude(item__media_type__in=("season", "episode"))
    latest = logs.select_related("item").order_by("-consumed_at").first()
    if latest is None:
        return found
    others = []
    stars = f", {stars_of(latest.rating)} stars" if latest.rating is not None else ""
    others.append(f"their latest log is {name_of(latest.item)}{stars}, {when(latest.consumed_at, today, zone)}.")
    again = logs.values("item").annotate(times=Count("id")).filter(times__gte=2).order_by("-times", "-item").first()
    item = Item.objects.filter(pk=again["item"]).first() if again else None
    if item is not None:
        others.append(f"they logged {name_of(item)} {again['times']} times, more than anything else.")
    start = date.fromordinal(today.toordinal() - LOVED_SINCE)
    loved = logs.filter(filters.log_day_range_q(user, start), rating__gte=LOVED_AT).select_related("item").order_by("-rating", "-consumed_at").first()
    if loved is not None:
        others.append(f"they gave {name_of(loved.item)} {stars_of(loved.rating)} stars lately.")
    first = logs.order_by("consumed_at").values_list("consumed_at", flat=True).first()
    if first is not None:
        others.append(f"they've been logging since {month_of(activity_rows.log_day(first, zone), today)}.")
    return found + ([others[seed % len(others)]] if seed % 3 else [])
