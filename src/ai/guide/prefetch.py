"""Work the tool model's first round would only ask for, done in code on arrival.

A message like "log whiplash 4.5" or "have i seen cure" always starts the same way:
the model reads it, asks for a search of the name, and reads the result. The name is
plain in the words, so the search runs at once and its result is handed to the model
as if it had asked: its first round already holds what its second would, and the card
is a model call sooner. A plain "what should i watch tonight" needs no model at all
before the posters: the suggestion runs in code and he says why. So does a plain
"log whiplash 4.5" of a film the search marks clear: the change is proposed in code,
and the model is only asked when there is anything to work out.

Only plain, whole messages are taken: a name with an "and", a comma or a kind word
in it, or anything unclear, is left to the model, which can always search again.
"""

import json
import re
from dataclasses import dataclass
from datetime import timedelta

from ai.guide import fame, steer

# A title as people type it: words, numbers and the marks inside names.
TITLE = r"(?P<title>[\w'\u2019:&.-]+(?: [\w'\u2019:&.-]+){0,6}?)"
RATING = r"(?:\s+(?:(?P<stars>[0-5](?:\.5)?)(?P<unit>\s*(?:stars?|/\s*5))?|(?P<heart>a heart)))?"
WHEN = r"(?:\s+(?P<when>today|yesterday|last night|tonight))?"
END = r"\s*[.!?]?$"
LOG_VERBS = r"(?P<verb>log|logged|rate|rated|watched|just watched|saw|just saw|finished|just finished|played|just played)"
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
# The verbs of a plain log that is proposed in code, for a film: they watched it.
# "Rate" is stars alone, "finished" is as often a show, and "last night" has a rule.
WATCHED = frozenset({"log", "logged", "watched", "just watched", "saw", "just saw"})
LOGGED_AT_ONCE = ("movie",)


@dataclass
class Plan:
    """What to do before the model's first round: a tool and its arguments."""

    tool: str
    args: dict
    # What a plain log asks for (stars, a heart, yesterday), or None for anything else.
    log: dict | None = None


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
            if len(title) < 2 or NOT_ONE.search(title):
                return None
            return Plan("search", {"query": title}, log=wanted_log(found) if pattern is PATTERNS[0] else None)
    return None


def wanted_log(found):
    """Return what a plain log asks for, or None when the model should read it."""
    verb, when = found.group("verb").lower(), (found.group("when") or "").lower()
    if verb not in WATCHED or when in ("last night", "tonight"):
        return None
    wanted = {"again": verb in ("log", "logged")}
    if found.group("stars"):
        wanted["stars"] = float(found.group("stars"))
        if not found.group("unit") and wanted["stars"].is_integer():
            # "toy story 3" could be the film, not three stars.
            wanted["number"] = str(int(wanted["stars"]))
    if found.group("heart"):
        wanted["heart"] = True
    if when == "yesterday":
        wanted["yesterday"] = True
    return wanted


def log_call(plan, memory, today, turn_id):
    """Return the log a plain message asks for, once the search names its title.

    That is a film the search marked clear, and only that one: with any doubt the
    model is asked, as it always could be. None when the model should take over.
    """
    if plan.log is None:
        return None
    clear = [key for key, signal in memory.signals.items() if signal.clear]
    if len(clear) != 1:
        return None
    row = memory.rows.get(clear[0]) or {}
    if (row.get("ref") or {}).get("media_type") not in LOGGED_AT_ONCE:
        return None
    seen = (row.get("user_state") or {}).get("diary_count")
    if seen and plan.log["again"]:
        # Stars on a film they have logged may be a change to that log, not another.
        return None
    if plan.log.get("number") and numbered(memory.rows.values(), plan.args["query"], plan.log["number"]):
        return None
    args = {"title": clear[0]}
    if "stars" in plan.log:
        args["stars"] = plan.log["stars"]
    if plan.log.get("heart"):
        args["heart"] = True
    if plan.log.get("yesterday"):
        args["date"] = (today - timedelta(days=1)).isoformat()
    if seen:
        args["rewatch"] = True
    return call_for("log", args, turn_id, "log")


def numbered(rows, query, number):
    """Return whether a found title is the query's name with this number: a sequel."""
    wanted = fame.name_of({"title": query})
    names = (fame.name_of(row) for row in rows)
    return any(name.startswith(f"{wanted} ") and number in name.split() for name in names)


def call_for(tool, args, turn_id, suffix=""):
    """Return the tool call the model would have made, in the form it makes it."""
    return {
        "id": f"{CALL_ID.format(turn_id)}{'_' + suffix if suffix else ''}",
        "type": "function",
        "function": {"name": tool, "arguments": json.dumps(args, ensure_ascii=False)},
    }
