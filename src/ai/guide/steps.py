"""What one change did on its day, told the way the feed tells a day.

Every save of progress, and every move between statuses, leaves a step of its own
(social.ProgressChange), and the feed adds up a day of them. A card he holds is about
one change, so it tells the steps that change left and no others: "2 issues" for two
more after five this morning, and where that takes them.
"""

from dataclasses import replace

from ai import tools
from ai.guide.scene import bar_number
from api.services import activity_list
from api.services.activity_rows import (
    EPISODE,
    MINUTE,
    PAGE,
    PERCENT,
    SEASON_LEVEL,
    ZERO,
    _pages_of,
    _percent_of,
    saved_number,
    typed_percent,
)
from social.models import ProgressChange

# The tools whose changes are told by their steps: a log has a row of its own.
TOOLS = ("update_progress", "set_status")


def newest():
    """Return the id of the newest step there is, which a change's own come after."""
    return ProgressChange.objects.order_by("-pk").values_list("pk", flat=True).first() or 0


def left_by(call, user, after):
    """Return the steps a call left on its title, and its seasons, in order."""
    ref = tools.show_ref(call["args"])
    title = {"item__source": ref["source"], "item__media_id": ref["media_id"]}
    return list(ProgressChange.objects.filter(pk__gt=after, actor=user, **title).select_related("item").order_by("pk"))


def saves(steps, *, first):
    """Return the steps that moved a number, in one unit: ``first``, when one is in it.

    Only a game's save moves two numbers, its playtime and its percent.
    """
    found = [step for step in steps if step.current_progress["kind"] not in ProgressChange.NOT_PROGRESS]
    return [step for step in found if step.current_progress["unit"] == first] or found


def unit_of(found):
    """Return the unit these saves are told in: a book's, as its last one was typed."""
    last = found[-1].current_progress
    return last["unit"] if typed_percent(last) is None else PERCENT


def spans(found):
    """Return where each save began and where it ended, in the unit they're told in."""
    unit, last = unit_of(found), found[-1].current_progress
    length = saved_number(last["max"]) if last["unit"] == PAGE else None

    def place(snapshot):
        if unit == PERCENT:
            return _percent_of(snapshot, length) or ZERO
        if unit == PAGE:
            return _pages_of(snapshot, length) or ZERO
        return saved_number(snapshot["value"]) or ZERO

    return [(place(save.previous_progress), place(save.current_progress)) for save in found]


def moved(steps):
    """Return how far these steps took a title and in which unit: below 0, back."""
    found = saves(steps, first=MINUTE)
    if not found:
        return ZERO, ""
    return sum((end - start for start, end in spans(found)), ZERO), unit_of(found)


# What a save is counted in, by the argument that gives it: a manga's or comic's is its
# own, whichever that is.
UNITS = {"pages": PAGE, "percent": PERCENT, "hours": MINUTE}


def back_from(steps, key):
    """Return where these steps took a title back from, as ``key`` says it, or None.

    A book they read in percent and one they read in pages are both told in what they
    just typed: at page 200 of 400, "40%" is back from 50.
    """
    found = saves(steps, first=UNITS.get(key))
    if not found:
        return None
    reached = spans(found)
    start, end = reached[0][0], reached[-1][1]
    if end >= start:
        return None
    return start / 60 if key == "hours" else bar_number(start)


def moves_of(steps):
    """Return the moves between statuses among these steps, as the feed stores them."""
    return [step.current_progress["move"] for step in steps if step.current_progress["kind"] == ProgressChange.STATUS]


def starts(steps):
    """Return whether the title was started by one of these steps."""
    return any(step.current_progress["kind"] == ProgressChange.START for step in steps)


def are_told(steps):
    """Return whether the feed has anything to say of these steps.

    Progress that goes back is a correction: the title itself shows where they are.
    """
    return bool(moved(steps)[0] > 0 or moves_of(steps) or starts(steps))


def told(row, steps):
    """Return the day's row as these steps alone make it."""
    amount, unit = moved(steps)
    amount = max(amount, ZERO)
    # A show's minutes, or the pages of a percent, are this change's share of the day's.
    share = amount / row.told if row.told and row.told_unit == unit else ZERO
    season = season_of(steps)
    return replace(
        row,
        told=amount,
        told_unit=unit,
        amount=round(row.amount * share),
        moves=moves_of(steps),
        started=starts(steps),
        place=row.place if season is None else {SEASON_LEVEL: season, EPISODE: standing(steps)["to"]},
    )


def season_of(steps):
    """Return the furthest season of a show that these steps moved, or None."""
    return max((step.item.season_number for step in steps if step.item.season_number is not None), default=None)


def standing(steps):
    """Return the bar these steps moved, from and to, and in words where that is.

    A show is counted by the season they are in, as the feed counts it.
    """
    season = season_of(steps)
    found = [save for save in saves(steps, first=PERCENT) if save.item.season_number == season]
    if not found:
        return None
    unit, reached = unit_of(found), spans(found)
    end = reached[-1][1]
    total = 100 if unit == PERCENT else saved_number(found[-1].current_progress["max"])
    return {
        "unit": activity_list.PLACE_UNITS[unit],
        "from": bar_number(reached[0][0]),
        "to": bar_number(end),
        "total": bar_number(total) if total else None,
        "where": where(unit, end, total),
    }


def where(unit, end, total):
    """Say where a title is up to in few words, as the app does (FeedStandingText)."""
    if unit == PAGE:
        return f"p. {activity_list.with_commas(end)}"
    if unit == PERCENT:
        return f"total {activity_list.number(end)}%"
    if unit == MINUTE:
        return activity_list.minutes_label(end)
    if total:
        return f"{activity_list.with_commas(end)}/{activity_list.with_commas(total)}"
    return f"{unit} {activity_list.with_commas(end)}"
