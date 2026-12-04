"""The day their words point at: "last night", "yesterday", "tuesday", "3 days ago".

A change is for a day, and the day decides what it is: a log of that title on that day
is the one to change, and with none on it the words more likely mean a new log.

Some words only point toward a day ("last weekend", "the other night", "in october").
Those are never a guess: he asks which, with the likeliest days to tap (``vague``), and
what they tap or type back is read as that day (``answered``).

Only words about the title count (``about``). The rest of a message has days of its own,
and so do names: "friday the 13th, better than anything last year" says neither.
"""

import re
from dataclasses import dataclass
from datetime import date, timedelta

WEEKDAYS = ("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")
MONTHS = ("january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december")
SATURDAY, SUNDAY, THURSDAY = 5, 6, 3
PHRASE = re.compile(
    rf"\b(last night|yesterday|today|tonight|this morning|this afternoon|this evening|{'|'.join(WEEKDAYS)})\b",
    re.IGNORECASE,
)
NUMBERS = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10}
COUNT = r"(?P<count>\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|a)"
# "3 days ago", "two days ago", "the day before yesterday": a day, counted back.
DAYS_AGO = re.compile(rf"\b{COUNT}\s+days?\s+ago\b", re.IGNORECASE)
WEEKS_AGO = re.compile(rf"\b{COUNT}\s+weeks?\s+ago\b", re.IGNORECASE)
BEFORE_LAST = re.compile(r"\b(?:day|night)\s+before\s+(?:last|yesterday)\b", re.IGNORECASE)
# Words that name the earlier log itself: "change my heat log", "fix that one".
NAMES_A_LOG = re.compile(
    r"\b(change|fix|edit|update|correct|actually|wrong|mistake|oops|the log|that log|my [\w' -]{1,30} log|old one)\b",
    re.IGNORECASE,
)
# Words that say it is another viewing.
ANOTHER_TIME = re.compile(r"\b(again|rewatch\w*|re-watch\w*|second time|another time|once more)\b", re.IGNORECASE)

# Days with a name, on the month and day they fall. Thanksgiving is the fourth thursday.
HOLIDAYS = {
    "thanksgiving": None,
    "christmas eve": (12, 24),
    "christmas": (12, 25),
    "new year's eve": (12, 31),
    "new years eve": (12, 31),
    "new year's day": (1, 1),
    "new years day": (1, 1),
    "new year's": (1, 1),
    "new years": (1, 1),
    "halloween": (10, 31),
    "valentine's day": (2, 14),
    "valentines day": (2, 14),
    "valentine's": (2, 14),
    "valentines": (2, 14),
    "the 4th of july": (7, 4),
    "4th of july": (7, 4),
    "fourth of july": (7, 4),
    "independence day": (7, 4),
}
CURLY = chr(0x2019)
HOLIDAY_NAMES = "|".join(re.escape(name).replace("'", f"['{CURLY}]") for name in sorted(HOLIDAYS, key=len, reverse=True))
ON_HOLIDAY = re.compile(rf"\b(?:on|for)\s+(?P<name>{HOLIDAY_NAMES})\b", re.IGNORECASE)
OVER_HOLIDAY = re.compile(
    rf"\b(?:over|during|around)\s+(?:the\s+)?(?P<name>{HOLIDAY_NAMES})(?:\s+(?:weekend|break|week))?\b",
    re.IGNORECASE,
)
MONTH_WORDS = "|".join([*MONTHS, "sept", *(name[:3] for name in MONTHS)])
IN_MONTH = re.compile(rf"\bin\s+(?P<month>{MONTH_WORDS})\b", re.IGNORECASE)
# A date in what they said ("nov 3", "3rd of november", "on 11/3", "on the 3rd"), which
# the model reads. "In november 4" is a month and stars.
NAMED_DATE = re.compile(
    rf"(?<!\bin\s)\b(?:{MONTH_WORDS})\.?\s+\d{{1,2}}(?:st|nd|rd|th)?\b(?!\.\d|\s*stars?)"
    rf"|\b\d{{1,2}}(?:st|nd|rd|th)?\s+(?:of\s+)?(?:{MONTH_WORDS})\b"
    r"|\bon\s+(?:\d{1,2}/\d{1,2}|the\s+\d{1,2}(?:st|nd|rd|th))\b",
    re.IGNORECASE,
)
# The most days he offers (they sit in one row of replies), and the fewest worth asking.
MOST_DAYS = 3
MIN_DAYS = 2
# The longest an answer to "which day?" can be: anything longer is a message of its own.
LONGEST_ANSWER = 6


@dataclass
class Vague:
    """Words that point toward a day without naming it, and the likeliest days."""

    # What they said, as they said it ("last weekend"), and where in their message.
    phrase: str
    span: tuple
    # The days to offer, oldest first, and what each is called on a reply.
    days: list
    labels: list

    def leaves_open(self, day, today):
        """Return whether the day the model gave a log (None for none) is a guess.

        It is when it's today's or one these words could mean. Any other is a date of
        theirs that nothing here reads ("the third of last november").
        """
        around = max(self.days[1] - self.days[0], timedelta(days=7))
        return day in (None, today) or self.days[0] - around <= day <= self.days[-1] + around


def phrase(said):
    """Return the words that name a day in what they said, as they said them, or ""."""
    found = PHRASE.search(said or "")
    return found.group(1).lower() if found else ""


def count_of(found):
    """Return the number in "3 days ago", "two days ago" or "a week ago"."""
    number = found.group("count").lower()
    return 1 if number == "a" else int(number) if number.isdigit() else NUMBERS[number]


def pointed(said, today):
    """Return the day their words point at, or None when they name none."""
    said = said or ""
    if found := DAYS_AGO.search(said):
        return today - timedelta(days=count_of(found))
    if BEFORE_LAST.search(said):
        return today - timedelta(days=2)
    if found := ON_HOLIDAY.search(said):
        return holiday_before(found.group("name"), today)
    words = phrase(said)
    if words in WEEKDAYS:
        # The latest one before today: "tuesday" said on a tuesday is last week's.
        return next(today - timedelta(days=gap) for gap in range(1, 8) if WEEKDAYS[(today - timedelta(days=gap)).weekday()] == words)
    if words in ("last night", "yesterday"):
        return today - timedelta(days=1)
    return today if words else None


def holiday_before(name, today):
    """Return the latest day called ``name`` ("thanksgiving") that isn't after today."""
    name = " ".join(name.lower().replace(CURLY, "'").split())
    for year in (today.year, today.year - 1):
        monthly = HOLIDAYS[name]
        day = thanksgiving(year) if monthly is None else date(year, *monthly)
        if day <= today:
            return day
    return None


def thanksgiving(year):
    """Return the fourth thursday of november."""
    first = date(year, 11, 1)
    return first + timedelta(days=(THURSDAY - first.weekday()) % 7 + 21)


# The days to offer for words that only point toward one.


def weekend(today, *, last, this=False):
    """Return the days of the weekend their words mean, as far as today allows.

    "Last weekend" said on a saturday or sunday is the one before this one. "This
    weekend" is this one's days so far, and nothing before the weekend has come.
    """
    if not last and today.weekday() >= SATURDAY:
        saturday = today - timedelta(days=today.weekday() - SATURDAY)
    elif this and today.weekday() >= THURSDAY:
        return []
    elif last and today.weekday() == SUNDAY:
        saturday = today - timedelta(days=8)
    else:
        saturday = today - timedelta(days=(today.weekday() - SATURDAY) % 7 or 7)
    return [saturday, saturday + timedelta(days=1)]


def back(today, *gaps):
    """Return the days this many days before today."""
    return [today - timedelta(days=gap) for gap in gaps]


def earlier_this_week(today):
    """Return the latest three days of this week before today."""
    monday = today - timedelta(days=today.weekday())
    return [monday + timedelta(days=gap) for gap in range(today.weekday())][-MOST_DAYS:]


def last_week(today):
    """Return the friday, saturday and sunday of the week before this one."""
    monday = today - timedelta(days=today.weekday() + 7)
    return [monday + timedelta(days=gap) for gap in (4, 5, 6)]


def weeks(today):
    """Return the first and last day of this week so far, and of the one before it.

    The model is told both. People say "last week" loosely, so a read of either that
    finds nothing gives the last seven days instead (tools.my_diary).
    """
    monday = today - timedelta(days=today.weekday())
    return (monday, today), (monday - timedelta(days=7), monday - timedelta(days=1))


def weeks_ago(today, found):
    """Return the day that many weeks back, and the days either side of it."""
    centre = today - timedelta(days=7 * count_of(found))
    return [centre - timedelta(days=1), centre, centre + timedelta(days=1)]


def in_month(number, today):
    """Return three days of the latest month of that number: its 5th, 15th, 25th."""
    year = today.year if number <= today.month else today.year - 1
    first = date(year, number, 1)
    end = (first.replace(day=28) + timedelta(days=4)).replace(day=1) - timedelta(days=1)
    return [day for day in (first.replace(day=5), first.replace(day=15), first.replace(day=25)) if day <= min(end, today)]


def in_named_month(today, found):
    """Return the days to offer for "in october"."""
    word = found.group("month").lower()
    return in_month(next(number for number, name in enumerate(MONTHS, 1) if name.startswith(word[:3])), today)


def last_month(today):
    """Return three days in the month before this one."""
    return in_month((today.replace(day=1) - timedelta(days=1)).month, today)


def last_year(today):
    """Return three days spread over last year."""
    return [date(today.year - 1, month, 15) for month in (3, 7, 11)]


def over(name, today):
    """Return the days of a holiday their words say they watched it over."""
    day = holiday_before(name, today)
    if day is None:
        return []
    # Thanksgiving's long weekend follows it; the others are around their day.
    first = day if " ".join(name.lower().split()) == "thanksgiving" else day - timedelta(days=1)
    return [first + timedelta(days=gap) for gap in range(MOST_DAYS)]


def over_the_break(today):
    """Return the days of the latest break: thanksgiving's, or after christmas."""
    thanks, christmas = holiday_before("thanksgiving", today), holiday_before("christmas", today)
    if christmas > thanks:
        return [christmas + timedelta(days=gap) for gap in (1, 2, 3)]
    return [thanks + timedelta(days=gap) for gap in range(MOST_DAYS)]


# What each kind of words points toward, and the days to offer for it. The first row
# that fits wins.
VAGUE = (
    (re.compile(r"\blast\s+weekend\b", re.IGNORECASE), lambda today, _: weekend(today, last=True)),
    (re.compile(r"\bthis\s+weekend\b", re.IGNORECASE), lambda today, _: weekend(today, last=False, this=True)),
    (re.compile(r"\b(?:over|on|at|during)\s+the\s+weekend\b", re.IGNORECASE), lambda today, _: weekend(today, last=False)),
    (re.compile(r"\bearlier\s+this\s+week\b", re.IGNORECASE), lambda today, _: earlier_this_week(today)),
    (
        re.compile(
            r"\b(?:the\s+other\s+(?:night|day|evening)|a\s+(?:few|couple(?:\s+of)?)\s+(?:days|nights)\s+ago|(?:a\s+)?(?:day|night)\s+or\s+two\s+ago"
            r"|the\s+(?:last|past)\s+few\s+days)\b",
            re.IGNORECASE,
        ),
        lambda today, _: back(today, 4, 3, 2),
    ),
    (re.compile(r"\b(?:last\s+week|the\s+week\s+before)\b", re.IGNORECASE), lambda today, _: last_week(today)),
    (WEEKS_AGO, weeks_ago),
    (re.compile(r"\b(?:last\s+month|a\s+while\s+ago|ages\s+ago|months?\s+ago|a\s+long\s+time\s+ago)\b", re.IGNORECASE), lambda today, _: last_month(today)),
    (re.compile(r"\bearlier\s+this\s+month\b", re.IGNORECASE), lambda today, _: in_month(today.month, today)),
    (re.compile(r"\b(?:last\s+year|years?\s+ago)\b", re.IGNORECASE), lambda today, _: last_year(today)),
    (IN_MONTH, in_named_month),
    (OVER_HOLIDAY, lambda today, found: over(found.group("name"), today)),
    (re.compile(r"\b(?:over|during)\s+the\s+(?:break|holidays?)\b", re.IGNORECASE), lambda today, _: over_the_break(today)),
)


def vague(said, today):
    """Return the Vague their words are, or None when they name a day or point at none.

    A message that also names a day ("yesterday", "nov 3") is that day's: nothing is
    asked. So is one that points at fewer than two days to choose from.
    """
    said = said or ""
    return None if pointed(said, today) is not None or NAMED_DATE.search(said) else toward(said, today)


def toward(said, today):
    """Return the Vague of the words that point toward a day, whatever day they name."""
    for pattern, offer in VAGUE:
        found = pattern.search(said)
        if found:
            options = sorted({day for day in offer(today, found) if day <= today})[-MOST_DAYS:]
            if len(options) >= MIN_DAYS:
                return Vague(found.group(0).lower(), found.span(), options, [label(day, today) for day in options])
    return None


# Where one part of a message ends: "4.5" and "11/3" are whole.
PART_END = re.compile(r"[.,;:!?()\n]+(?:\s+|$)")
# Words that say they watched, read or played it.
WATCHED = re.compile(
    r"\b(?:saw|seen|caught|beat|binged|gave|give|read|reread|heard|listened|finished|log(?:ged)?|rated?|(?:re)?(?:watched|played))\b",
    re.IGNORECASE,
)
# What follows one of these is about something else: "better than last year".
ELSEWHERE = re.compile(r"\b(?:than|since|until|till|when|because|started|began|bought|added|planned|knew|came\s+out)\b", re.IGNORECASE)
DAY_WORDS = (DAYS_AGO, BEFORE_LAST, ON_HOLIDAY, NAMED_DATE, PHRASE, *(pattern for pattern, _ in VAGUE))
# Stand where a title's name was, whose words are never theirs: the one a day is wanted
# for, and any other.
NAME, OTHER = "\ufffc", "\ufffd"
# How a part goes on about the title before it: "with my brother, last weekend".
GOES_ON = re.compile(r"\s*(?:with|at|on|in|alone|together|both|all|went)\b", re.IGNORECASE)
# After a day, these make it what the part is about: "last week was awful".
ITSELF = re.compile(r"\s*(?:was|were|is|has|had|felt|sucked)\b", re.IGNORECASE)


def about(said, names):
    """Return what they said about watching these titles, with none of its other words.

    That is each part of the message that names one, says they watched it, or is a day
    and nothing else ("heat 4.5, last weekend"), as far as it is about that.
    """
    for name in names:
        said = without_name(said or "", name)
    parts = [ELSEWHERE.split(part)[0] for part in PART_END.split(said)]
    return ", ".join(part for part in parts if NAME in part or WATCHED.search(part) or only_a_day(part))


def without_name(said, name, mark=NAME):
    """Return what they said with a title's name taken out, however much of it is there.

    A name they typed in part ("friday 13th") still has no day of theirs in it, and one
    that is half of a day (Weekend, in "last weekend") isn't there.
    """
    whole = re.sub(r"^the\s+", "", name, flags=re.IGNORECASE)
    for form in (whole, re.split(r"\s*[:\u2013\u2014]", whole)[0]):
        rest, found = re.subn(rf"(?<!\w)(?<!last\s)(?<!this\s){re.escape(form)}(?!\w)", mark, said, count=1, flags=re.IGNORECASE)
        if found:
            return rest
    for word in [found.group(0) for pattern in DAY_WORDS for found in pattern.finditer(name)]:
        said = re.sub(re.escape(word), mark, said, flags=re.IGNORECASE)
    return said


def left_open(said, names, others, day, today):
    """Return the Vague that a log's day is still open by, or None when it is settled.

    ``names`` are what its title is called, ``others`` what the other titles they are
    logging are, and ``day`` the model's own, None for none. That stands when it is the
    day they named, or a date that words here don't read. A log with no day is never
    today's when all they did was point at another.
    """
    words = told_of(said, names, others)
    found, given = toward(words, today), day or today
    if found is None or given == pointed(words, today) or (given != today and NAMED_DATE.search(words)):
        return None
    return found if found.leaves_open(day, today) else None


def told_of(said, names, others):
    """Return their words that say when they watched one title of a message's several.

    A title they call something else ("lotr") isn't in them by name: then every day is
    its own that isn't another title's, or what a part is about ("last week was awful").
    """
    for name in sorted({*names, *others}, key=len, reverse=True):
        said = without_name(said, name, NAME if name in names else OTHER)
    parts = [ELSEWHERE.split(part)[0] for part in PART_END.split(said)]
    own = [own_words(part) for part in parts if NAME in part or (OTHER not in part and goes_on(part))]
    if NAME in said or any(map(day_in, own)):
        return ", ".join(own)
    dated = [part for part in parts if (found := day_in(part)) and not ITSELF.match(part, found.end())]
    return ", ".join([part for part in dated if OTHER not in part] or dated)


def own_words(part):
    """Return the words of a part about several titles that say the day of this one.

    They follow its name ("heat last weekend and sinners yesterday"), or come before it
    where the part opens with a day. With no day in them, the part's is every title's.
    """
    pieces = re.split(f"([{NAME}{OTHER}])", part)
    side = -1 if day_in(pieces[0]) else 1
    own = " ".join(pieces[place + side] for place in range(1, len(pieces), 2) if pieces[place] == NAME)
    return own if OTHER in part and day_in(own) else part


def goes_on(part):
    """Return whether a part that names no title is about watching the one before it."""
    found = day_in(part)
    start = found.end() if found and not part[: found.start()].strip() else 0
    return bool(WATCHED.search(part) or only_a_day(part) or GOES_ON.match(part, start))


def day_in(words):
    """Return the first words here that name a day or point toward one, or None."""
    found = [match for pattern in DAY_WORDS if (match := pattern.search(words))]
    return min(found, key=lambda match: match.start(), default=None)


def only_a_day(part):
    """Return whether a part of what they said is a day, and nothing else."""
    rest = part
    for pattern in DAY_WORDS:
        rest = pattern.sub(" ", rest)
    return rest != part and not FILLER.sub(" ", rest.lower()).strip()


def split_off(said, today):
    """Return what they said without the vague words that end it, and the Vague or None.

    Before anything else they may be part of a name: "last week tonight".
    """
    found = vague(said, today)
    if found is None or said[found.span[1] :].strip(" .!?"):
        return said, None
    return said[: found.span[0]].strip(" ,"), found


def label(day, today):
    """Say a day the way a friend would: "today", "yesterday", "saturday", "nov 9"."""
    gap = (today - day).days
    if gap == 0:
        return "today"
    if gap == 1:
        return "yesterday"
    if 0 < gap < 7:
        return WEEKDAYS[day.weekday()]
    return f"{MONTHS[day.month - 1][:3]} {day.day}"


# Reading what they tap or type for "which day?".
FILLER = re.compile(
    r"\b(on|the|it|was|i|think|um|uh|maybe|probably|yeah|yes|yep|actually|its|it's|that|day|night|evening|of|last|this"
    r"|pretty|sure|guess|im|i'm|please|pls|ok|okay|so|no|mean|meant|for|back)\b",
)
# The words left in an answer once the filler is out: any other is a message of its own.
ANSWER_WORDS = {
    *WEEKDAYS,
    *MONTHS,
    *(name[:3] for name in MONTHS),
    *NUMBERS,
    "sept",
    "yesterday",
    "today",
    "tonight",
    "morning",
    "afternoon",
    "ago",
    "days",
    "week",
    "weeks",
    "before",
    "a",
    "st",
    "nd",
    "rd",
    "th",
}
DAY_NUMBER = re.compile(r"^(?P<day>\d{1,2})(?:st|nd|rd|th)?$")
MONTH_NAMES = "|".join(name[:3] for name in MONTHS)
MONTH_DAY = re.compile(rf"^(?P<month>{MONTH_NAMES})[a-z]*\.?\s+(?P<day>\d{{1,2}})(?:st|nd|rd|th)?$")
DAY_MONTH = re.compile(rf"^(?P<day>\d{{1,2}})(?:st|nd|rd|th)?\s+(?:of\s+)?(?P<month>{MONTH_NAMES})[a-z]*\.?$")
SLASHED = re.compile(r"^(?P<month>\d{1,2})/(?P<day>\d{1,2})$")


def answered(said, offered, today, asked=None):
    """Return the day their words answer "which day?" with, or None.

    ``offered`` are the days he showed, by the names they had on the day he ``asked``:
    "yesterday" tapped after midnight is the day it said then. A short answer is a day:
    one he offered by its name, a weekday, "the 14th", "oct 5", "11/14", "yesterday". A
    longer one is a message of its own.
    """
    words = " ".join((said or "").lower().replace(CURLY, "'").split()).strip(" .!?,")
    if not words or len(words.split()) > LONGEST_ANSWER:
        return None
    named = {label(day, asked or today): day for day in offered}
    if words in named:
        return named[words]
    bare = " ".join(FILLER.sub(" ", words).split())
    if any(word not in ANSWER_WORDS for word in re.findall(r"[a-z']+", bare)):
        return None
    found = pointed(words, today)
    if found is not None and found != today:
        return found
    return numbered(bare, offered, today)


def numbered(words, offered, today):
    """Return the day a date in words is ("14th", "oct 5", "11/14"), or None."""
    if found := DAY_NUMBER.match(words):
        number = int(found.group("day"))
        return next((day for day in offered if day.day == number), None) or latest_day_numbered(number, today)
    if found := MONTH_DAY.match(words) or DAY_MONTH.match(words):
        month = next(number for number, name in enumerate(MONTHS, 1) if name.startswith(found.group("month")))
        return dated(month, int(found.group("day")), offered, today)
    if found := SLASHED.match(words):
        return dated(int(found.group("month")), int(found.group("day")), offered, today)
    return None


def latest_day_numbered(number, today):
    """Return the latest day before today that is this day of its month."""
    for gap in range(1, 63):
        day = today - timedelta(days=gap)
        if day.day == number:
            return day
    return None


def dated(month, number, offered, today):
    """Return a day this year (last year's if it hasn't come), or None."""
    for day in offered:
        if (day.month, day.day) == (month, number):
            return day
    try:
        found = date(today.year, month, number)
    except ValueError:
        return None
    return found if found < today else date(today.year - 1, month, number) if found > today else None
