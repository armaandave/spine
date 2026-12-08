"""What a count says besides its number: the true specifics a friend would add.

"150 films" says little, and "150 films. november alone was 31" is a person talking.
The facts here come from the same rows Stats counts titles from, so each one is true:
the biggest month, the pace against last year at this date, the latest one, how many
got five stars, the one watched most often. The voice may say one of them with the
number; none of them is praise, because praise would fit anybody.

The number itself is always the code's. The tool model adds up what a read found, or
counts its rows, and is often one or two off ("15 titles" of 14), and his voice says
what its facts say: so a sentence of them with another number goes.
"""

import re
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import date

from django.db.models import Count

from ai.guide import facts
from ai.guide.voice import NUMBER_WORDS
from api.services import activity_rows
from app.models import Item

# A month is the biggest only with this many titles in it, and others to compare it to.
MIN_MONTH = 3
# Months that share the most titles are named together up to this many.
MAX_TIED = 3
# The fewest is only named when at least this many other months (years) were over.
MIN_COMPARED = 2
# A title logged this many times in the stretch is the one they came back to.
MIN_TIMES = 2
# The longest a stretch is that the model is handed a month by month breakdown of,
# a year by year one being what a longer stretch gets.
MAX_MONTHS = 13
# The words for more than one of what a read counts, and what they count.
THINGS = {
    **dict.fromkeys(("titles", "things", "items", "of them", "of these", "of those"), "title"),
    **dict.fromkeys(("logs", "entries"), "log"),
    **{plural: kind for kind, plural in facts.PLURALS.items()},
    "movies": "movie",
}
# A number with one of these is how long or how good something is: "4 star films".
MEASURES = "star|minute|hour|page|episode|season|chapter|issue|year|month|week|day|percent|time"
# "15 titles", "9 finished films", "five of them". The first 12 or the top 10 are a few
# he names, not how many there are.
COUNT = re.compile(
    rf"(?<![\w.:#-])(?<!top )(?<!first )(?<!last )(?P<number>\d[\d,]*|{'|'.join(NUMBER_WORDS)})(?: of (?:the|their|your))?"
    rf"(?: (?!(?:{MEASURES})s?\b)[a-z'-]+)? (?P<thing>{'|'.join(THINGS)})\b",
    re.IGNORECASE,
)
# A year stands before them too: "2025 films".
YEARS = range(1900, 2101)
SENTENCE_END = re.compile(r"(?<=[.!?])\s+")


@dataclass
class Counted:
    """What a count knows: how long its stretch was, and what is worth saying."""

    # The months that have a title in them.
    months: int = 0
    # Titles per month ("2026-11": 31) for a stretch short enough to read that way,
    # and titles per year ("2025": 118) for a longer one.
    by_month: dict = field(default_factory=dict)
    by_year: dict = field(default_factory=dict)
    # True sentences for the voice, best first.
    notes: list = field(default_factory=list)


def miscounted(sentence, how_many):
    """Return what a sentence counts wrong ("title", "movie", "log"), or None.

    ``how_many`` has the numbers the reads of this turn found, by what they count
    (toolset.Memory). What no read counted isn't judged.
    """
    for found in COUNT.finditer(sentence):
        thing, number = THINGS[found["thing"].lower()], found["number"].lower().replace(",", "")
        number = int(NUMBER_WORDS.get(number, number))
        known = how_many[thing]
        if known and number > 1 and number not in YEARS and number not in known | how_many["part"]:
            return thing
    return None


def right(said, how_many):
    """Return the tool model's facts with no count in them but the code's.

    A sentence that counts wrong goes. The number it should have said is said instead,
    when only one can be meant.
    """
    kept = []
    for sentence in SENTENCE_END.split(said):
        wrong = miscounted(sentence, how_many)
        if wrong is None:
            kept.append(sentence)
        elif len(how_many[wrong]) == 1:
            kept.append(f"{min(how_many[wrong])} {'logs' if wrong == 'log' else facts.PLURALS.get(wrong, 'titles')} in all.")
    return " ".join(dict.fromkeys(kept))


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


def by_year(months):
    """Return how many titles each year had, from the titles of its months."""
    years = defaultdict(set)
    for (year, _), ids in months.items():
        years[year] |= ids
    return {str(year): len(ids) for year, ids in sorted(years.items())}


def joined(names):
    """Return names as a person lists them: "a", "a and b", "a, b and c"."""
    return names[0] if len(names) == 1 else f"{', '.join(names[:-1])} and {names[-1]}"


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
    return [f"{joined(names)} tied for their biggest month, with {most} each."]


def most_and_fewest(rows, current, unit, *, whole):
    """Say which month (or year) had the most titles, what came next, and the fewest.

    ``rows`` has what each is called ("march", "2025") and how many titles it had,
    oldest first. ``current`` is the one still going: it isn't over, so it can't be the
    fewest.
    ``whole`` is whether none was left out between the first and the last (one with
    nothing in it isn't in a count), since the fewest is only known then. Every number a
    line may say is in the words, how many of them tied included.
    """
    if len(rows) == 1:
        ((name, number),) = rows.items()
        return f"all {number} were in {name}."
    most = max(rows.values())
    top = [name for name, number in rows.items() if number == most]
    if len(top) == 1:
        said = [f"{top[0]} had the most, with {most}."]
        runner_up = max(number for number in rows.values() if number < most)
        second = [name for name, number in rows.items() if number == runner_up]
        if len(second) == 1:
            said.append(f"{second[0]} came next, with {runner_up}.")
    elif len(top) <= MAX_TIED:
        said = [f"{joined(top)} tied for the most, with {most} each."]
    else:
        said = [f"{len(top)} {unit}s tied for the most, with {most} each: {joined(top)}."]
    over = {name: number for name, number in rows.items() if name != current}
    fewest = min(over.values(), default=most)
    low = [name for name, number in over.items() if number == fewest]
    if whole and fewest < most and len(low) == 1 and len(over) > MIN_COMPARED:
        said.append(f"{low[0]} had the fewest, with {fewest}.")
    if current in rows:
        said.append(f"{current} is still going, with {rows[current]} so far.")
    return " ".join(said)


def when_facts(found, today, kind):
    """Return the facts for "which month" or "which year" from a count, or None."""
    words = facts.PLURALS.get(kind, "titles")
    if found.get("by_month"):
        unit = "month"
        months = {(int(key[:4]), int(key[5:])): number for key, number in found["by_month"].items()}
        rows = {month_name(*key, today): number for key, number in months.items()}
        current = month_name(today.year, today.month, today)
        ordinals = [year * 12 + month for year, month in months]
    elif found.get("by_year"):
        unit, rows, current = "year", dict(found["by_year"]), str(today.year)
        ordinals = [int(year) for year in rows]
    else:
        return None
    said = most_and_fewest(rows, current, unit, whole=max(ordinals) - min(ordinals) + 1 == len(ordinals))
    return f"they asked which {unit} had the most {words}. {said}"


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
    counted = Counted(months=len(months))
    if len(months) <= MAX_MONTHS:
        counted.by_month = {f"{year}-{month:02d}": len(ids) for (year, month), ids in sorted(months.items())}
    else:
        counted.by_year = by_year(months)
    counted.notes = [
        *biggest_month(months, today),
        *pace(scope, total, start, end, today),
        *five_stars(scope),
        *latest(scope, today),
        *most_logged(scope),
    ]
    return counted
