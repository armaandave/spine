"""Work the tool model's first round would only ask for, done in code on arrival.

A message like "log whiplash 4.5" or "have i seen cure" always starts the same way:
the model reads it, asks for a search of the name, and reads the result. The name is
plain in the words, so the search runs at once and its result is handed to the model
as if it had asked: its first round already holds what its second would, and the card
is a model call sooner. A plain "what should i watch tonight" needs no model at all
before the posters: the suggestion runs in code and he says why.

Only plain, whole messages are taken: a name with an "and", a comma or a kind word
in it, or anything unclear, is left to the model, which can always search again.
"""

import json
import re
from dataclasses import dataclass

from ai.guide import steer

# A title as people type it: words, numbers and the marks inside names.
TITLE = r"(?P<title>[\w'\u2019:&.-]+(?: [\w'\u2019:&.-]+){0,6}?)"
RATING = r"(?:\s+(?:[0-5](?:\.5)?(?:\s*(?:stars?|/\s*5))?|a heart))?"
WHEN = r"(?:\s+(?:today|yesterday|last night|tonight))?"
END = r"\s*[.!?]?$"
LOG_VERBS = r"(?:log|logged|rate|rated|watched|just watched|saw|just saw|finished|just finished|played|just played)"
ASK_VERBS = r"(?:have i|did i)\s+(?:seen|watched|played|read|logged|see|watch|play|log)"
SHELF_VERBS = r"(?:drop|dropped|pause|paused|plan|start|started)"

PATTERNS = [
    re.compile(rf"^{LOG_VERBS}\s+{TITLE}{RATING}{WHEN}{END}", re.IGNORECASE),
    re.compile(rf"^{ASK_VERBS}\s+{TITLE}{END}", re.IGNORECASE),
    re.compile(rf"^what did i (?:give|rate)\s+{TITLE}{END}", re.IGNORECASE),
    re.compile(rf"^{SHELF_VERBS}\s+{TITLE}{END}", re.IGNORECASE),
    re.compile(rf"^put\s+{TITLE}\s+on\s+(?:pause|hold)(?:\s+for now)?{END}", re.IGNORECASE),
    re.compile(rf"^add\s+{TITLE}\s+to\s+(?:my\s+)?(?:watchlist|planning|plan)(?:\s+list)?{END}", re.IGNORECASE),
]
# Words in a name that mean it is not one title, or not only a title.
NOT_ONE = re.compile(
    r"\b(and|or|then|also|both|them|it|that|this|movie|film|show|series|game|book|album|anime|manga|comic)\b|[,;]",
    re.IGNORECASE,
)
# What a plain ask for a suggestion is, and what it wants to do with it.
TO_WORDS = {"watch": "watch", "read": "read", "play": "play", "listen": "listen"}
WANT = re.compile(r"\b(watch|read|play|listen)\b", re.IGNORECASE)
CALL_ID = "call_first_{}"


@dataclass
class Plan:
    """What to do before the model's first round: a tool and its arguments."""

    tool: str
    args: dict


def plan(text):
    """Return the Plan for a whole, plain message, or None to leave it to the model."""
    text = " ".join((text or "").split())
    if not text or len(text) > 80:
        return None
    if steer.PLAIN_ASK.match(text):
        found = WANT.search(text)
        return Plan("suggest", {"to": TO_WORDS[found.group(1).lower()]} if found else {})
    for pattern in PATTERNS:
        found = pattern.match(text)
        if found:
            title = found.group("title").strip(" .")
            return None if len(title) < 2 or NOT_ONE.search(title) else Plan("search", {"query": title})
    return None


def call_for(tool, args, turn_id):
    """Return the tool call the model would have made, in the form it makes it."""
    return {
        "id": CALL_ID.format(turn_id),
        "type": "function",
        "function": {"name": tool, "arguments": json.dumps(args, ensure_ascii=False)},
    }
