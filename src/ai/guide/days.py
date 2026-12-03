"""The day their words point at: "last night", "yesterday", "tuesday".

A change is for a day, and the day decides what it is: a log of that title on that day
is the one to change, and with none on it the words more likely mean a new log.
"""

import re
from datetime import timedelta

WEEKDAYS = ("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")
PHRASE = re.compile(
    rf"\b(last night|yesterday|today|tonight|this morning|this afternoon|this evening|{'|'.join(WEEKDAYS)})\b",
    re.IGNORECASE,
)
# Words that name the earlier log itself: "change my heat log", "fix that one".
NAMES_A_LOG = re.compile(
    r"\b(change|fix|edit|update|correct|actually|wrong|mistake|oops|the log|that log|my [\w' -]{1,30} log|old one)\b",
    re.IGNORECASE,
)
# Words that say it is another viewing.
ANOTHER_TIME = re.compile(r"\b(again|rewatch\w*|re-watch\w*|second time|another time|once more)\b", re.IGNORECASE)


def phrase(said):
    """Return the words that name a day in what they said, as they said them, or ""."""
    found = PHRASE.search(said or "")
    return found.group(1).lower() if found else ""


def pointed(said, today):
    """Return the day their words point at, or None when they name none."""
    words = phrase(said)
    if not words:
        return None
    if words in ("last night", "yesterday"):
        return today - timedelta(days=1)
    if words in WEEKDAYS:
        # The latest one before today: "tuesday" said on a tuesday is last week's.
        return next(today - timedelta(days=gap) for gap in range(1, 8) if WEEKDAYS[(today - timedelta(days=gap)).weekday()] == words)
    return today
