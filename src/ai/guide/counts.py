"""What a count says besides its number: the true specifics a friend would add.

"150 films" says little, and "150 films. november alone was 31" is a person talking.
The facts here come from the same rows Stats counts titles from, so each one is true:
the biggest month, the pace against last year at this date, the latest one, how many
got five stars, the one watched most often. The voice may say one of them with the
number; none of them is praise, because praise would fit anybody.
"""

from collections import defaultdict
from dataclasses import dataclass, field
from datetime import date

from django.db.models import Count

from ai.guide import facts
from api.services import activity_rows
from app.models import Item

# A month is the biggest only with this many titles in it, and others to compare it to.
MIN_MONTH = 3
# Months that share the most titles are named together up to this many.
MAX_TIED = 3
# A title logged this many times in the stretch is the one they came back to.
MIN_TIMES = 2
# The longest a stretch is that the model is handed a month by month breakdown of.
MAX_MONTHS = 13
# What a stretch's kind of title is called, once it isn't "titles".
KIND_WORDS = {"movie": "films", "tv": "shows", "anime": "anime", "book": "books", "game": "games"}


@dataclass
class Counted:
    """What a count knows: how long its stretch was, and what is worth saying."""

    # The months that have a title in them, and whether the stretch is all of time.
    months: int = 0
    all_time: bool = False
    # Titles per month ("2026-11": 31), for a stretch short enough to read that way.
    by_month: dict = field(default_factory=dict)
    # True sentences for the voice, best first.
    notes: list = field(default_factory=list)


def a_year_back(day):
    """Return a day a year earlier: the same date, or the 28th for a February 29."""
    try:
        return day.replace(year=day.year - 1)
    except ValueError:
        return day.replace(year=day.year - 1, day=28)


def titles_in(scope, start, end):
    """Return the ids of the titles Stats counts for the scope's kinds in two days."""
    rows = activity_rows.in_range(scope.calculation().rows, start_date=start, end_date=end)
    return {row.title_id for row in rows if row.bucket in scope.calculated_types and row.counts_title}


def by_month(scope):
    """Return the titles with something counted in each month of the scope's range."""
    months = defaultdict(set)
    for row in scope.calculated_rows():
        if row.counts_title:
            months[(row.day.year, row.day.month)].add(row.title_id)
    return months


def month_name(year, month, today):
    """Return a month as a person says it: "march", or "march 2025" in another year."""
    name = f"{date(year, month, 1):%B}".lower()
    return name if year == today.year else f"{name} {year}"


def biggest_month(months, today):
    """Say which month had the most titles, when there are others and a few of them.

    Months that share the most are named together, and more than three of them is no
    month standing out, so nothing is said.
    """
    if len(months) < 2:
        return []
    most = max(len(ids) for ids in months.values())
    top = sorted(key for key, ids in months.items() if len(ids) == most)
    if most < MIN_MONTH or len(top) > MAX_TIED:
        return []
    names = [month_name(year, month, today) for year, month in top]
    if len(names) == 1:
        return [f"{names[0]} was their biggest month, with {most}."]
    return [f"{', '.join(names[:-1])} and {names[-1]} tied for their biggest month, with {most} each."]


def pace(scope, total, start, end, today):
    """Say how this year's count stands against last year's at the same date."""
    if start != today.replace(month=1, day=1) or end != today:
        return []
    before = len(titles_in(scope, a_year_back(start), a_year_back(today)))
    if not before:
        return []
    gap = total - before
    if gap == 0:
        return [f"the same as at this date last year, {before}."]
    return [f"{abs(gap)} {'ahead of' if gap > 0 else 'behind'} this date last year, when it was {before}."]


def latest(scope, today):
    """Say which title they counted last, and when."""
    found = scope.entries.annotate(day=scope.log_day(), stats_title_id=scope.title_id())
    row = found.order_by("-day", "-pk").values_list("stats_title_id", "day").first()
    item = Item.objects.filter(pk=row[0]).first() if row else None
    if item is None:
        return []
    return [f"the latest was {facts.name_of(item)}, {facts.since(row[1], today)}."]


def five_stars(scope):
    """Say how many titles got five stars in their logs."""
    found = scope.entries.filter(rating__gte=10).annotate(stats_title_id=scope.title_id())
    count = found.values("stats_title_id").distinct().count()
    return [f"{count} of them got five stars."] if count else []


def most_logged(scope):
    """Say which title they logged most often in the stretch, when more than once."""
    top = (
        scope.entries.exclude(item__media_type__in=("season", "episode"))
        .annotate(stats_title_id=scope.title_id())
        .values("stats_title_id")
        .annotate(times=Count("id"))
        .order_by("-times", "stats_title_id")
        .first()
    )
    item = Item.objects.filter(pk=top["stats_title_id"]).first() if top and top["times"] >= MIN_TIMES else None
    if item is None:
        return []
    return [f"they logged {facts.name_of(item)} {top['times']} times, more than anything else."]


def read(scope, total, start, end, today):
    """Return what a count knows: its months and its true specifics."""
    months = by_month(scope)
    counted = Counted(months=len(months), all_time=scope.is_all_time)
    if len(months) <= MAX_MONTHS:
        counted.by_month = {f"{year}-{month:02d}": len(ids) for (year, month), ids in sorted(months.items())}
    counted.notes = [
        *biggest_month(months, today),
        *pace(scope, total, start, end, today),
        *five_stars(scope),
        *latest(scope, today),
        *most_logged(scope),
    ]
    return counted
