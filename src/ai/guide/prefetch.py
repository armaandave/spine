"""Work the tool model's first round would only ask for, done in code on arrival.

A message like "log whiplash 4.5" or "have i seen cure" always starts the same way:
the model reads it, asks for a search of the name, and reads the result. The name is
plain in the words, so the search runs at once and its result is handed to the model
as if it had asked: its first round already holds what its second would, and the card
is a model call sooner. A plain "what should i watch tonight" needs no model at all
before the posters: the suggestion runs in code and he says why. So does a plain
"log whiplash 4.5" of a film the search marks clear: the change is proposed in code,
and "have i seen cure" of a title it marks clear is answered in code from what the
search says about them and it. The model is only asked when there is anything to
work out.

Only plain, whole messages are taken: a name with an "and", a comma or a kind word
in it, or anything unclear, is left to the model, which can always search again. "Loved
it" after the rest is a heart, and "death weekend last weekend, loved it" is a log with
no verb: their own words are searched for, where the model thinks of a title it knows.
"""

import json
import re
from dataclasses import dataclass
from datetime import timedelta

from ai import tools
from ai.guide import days, fame, steer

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
# A title with its day, and how they felt about it, is a log without its verb.
NO_VERB = re.compile(rf"^{TITLE}{RATING}{WHEN}{END}", re.IGNORECASE)
NOT_A_LOG = re.compile(
    r"^(?:i|we|my|who|what|when|where|why|how|did|do|does|is|was|are|were|can|could|should|would|have|has|had"
    r"|add|put|make|give|gave|change|delete|remove|undo|move|mark|set|heart|unheart)\b",
    re.IGNORECASE,
)
# How they felt about it, after the rest. Only "loved it" is something to save.
FELT = re.compile(
    r"[\s,.;!-]+(?:and\s+)?(?:i\s+)?(?:really\s+|absolutely\s+|so\s+)?(?P<felt>loved|liked|enjoyed|hated)\s+it(?:\s+so\s+much|\s+a\s+lot)?\s*[.!]*$",
    re.IGNORECASE,
)
# Words in a name that mean it is not one title, or not only a title.
NOT_ONE = re.compile(
    r"\b(and|or|then|also|both|them|it|that|this|movie|film|show|series|game|book|album|anime|manga|comic)\b|[,;]",
    re.IGNORECASE,
)
# What a plain ask for a suggestion is, and what it wants to do with it.
TO_WORDS = {"watch": "watch", "read": "read", "play": "play", "listen": "listen"}
WANT = re.compile(r"\b(watch|read|play|listen)\b", re.IGNORECASE)
READS = {1: "seen", 2: "gave"}
CALL_ID = "call_first_{}"
# The verbs of a plain log that is proposed in code, for a film: they watched it.
# "Rate" is stars alone, and "finished" is as often a show.
WATCHED = frozenset({"log", "logged", "watched", "just watched", "saw", "just saw"})
LOGGED_AT_ONCE = ("movie",)
# The kinds a plain "have i seen" or "what did i give" is answered for in code.
ANSWERED_AT_ONCE = ("movie", "book", "game")


@dataclass
class Plan:
    """What to do before the model's first round: a tool and its arguments."""

    tool: str
    args: dict
    # What a plain log asks for (stars, a heart, yesterday), or None for anything else.
    log: dict | None = None
    # "seen" for a plain "have i seen", "gave" for "what did i give", else None.
    read: str | None = None


def plan(text, today=None):
    """Return the Plan for a whole, plain message, or None to leave it to the model.

    A log's day words that only point toward a day ("last weekend") aren't part of the
    title: it is searched without them, and the engine asks which day. A day alone
    ("log friday") is left to the model, which knows what they were talking about.
    """
    text = " ".join((text or "").split())
    if not text or len(text) > 80:
        return None
    if steer.PLAIN_ASK.match(text):
        found = WANT.search(text)
        return Plan("suggest", {"to": TO_WORDS[found.group(1).lower()]} if found else {})
    felt = FELT.search(text)
    logged, toward = days.split_off(text[: felt.start()] if felt else text, today) if today is not None else (text, None)
    for index, pattern in enumerate(PATTERNS):
        found = pattern.match(logged if index == 0 else text)
        if found:
            return search_for(found, felt, read=READS.get(index), logs=index == 0)
    found = NO_VERB.match(logged)
    if found and (toward or found.group("when")) and (felt or found.group("stars") or found.group("heart")) and not NOT_A_LOG.match(logged):
        return search_for(found, felt, logs=True)
    return None


def search_for(found, felt, *, logs, read=None):
    """Return the Plan that searches a plain message's title, None if it isn't one."""
    title = found.group("title").strip(" .")
    if len(title) < 2 or NOT_ONE.search(title) or days.only_a_day(title):
        return None
    return Plan("search", {"query": title}, log=wanted_log(found, felt) if logs else None, read=read)


def wanted_log(found, felt=None):
    """Return what a plain log asks for, or None when the model should read it."""
    verb, when = (found.groupdict().get("verb") or "log").lower(), (found.group("when") or "").lower()
    if verb not in WATCHED:
        return None
    wanted = {"again": verb in ("log", "logged")}
    if found.group("stars"):
        wanted["stars"] = float(found.group("stars"))
        if not found.group("unit") and wanted["stars"].is_integer():
            # "toy story 3" could be the film, not three stars.
            wanted["number"] = str(int(wanted["stars"]))
    if found.group("heart") or (felt and felt.group("felt").lower() == "loved"):
        wanted["heart"] = True
    if when in ("yesterday", "last night"):
        wanted["yesterday"] = True
    return wanted


def settled_call(plan, memory, today, turn_id):
    """Return the call a plain message makes once its search names the title, or None.

    That is a title the search marked clear, and only that one: with any doubt the
    model is asked, as it always could be.
    """
    clear = [key for key, signal in memory.signals.items() if signal.clear]
    if len(clear) != 1:
        return None
    row = memory.rows.get(clear[0]) or {}
    kind = (row.get("ref") or {}).get("media_type")
    if plan.log is not None and kind in LOGGED_AT_ONCE:
        return log_call(plan, memory, clear[0], today, turn_id)
    if plan.read and kind in ANSWERED_AT_ONCE:
        args = {"hold": "title", "title": clear[0], "facts": facts_of(plan, row)}
        return call_for("answer", args, turn_id, "answer")
    return None


def facts_of(plan, row):
    """Return in a sentence what their data says about a title they asked about."""
    found = tools.brief(row)
    year = f" ({found['year']})" if found.get("year") else ""
    name = f"{found['title']}{year}"
    stars = found.get("your_stars")
    if found.get("logs"):
        count = found["logs"]
        state = f"in their diary with {count} log{'s' if count > 1 else ''}"
        state += f", the last on {found['last_logged']}" if found.get("last_logged") else ""
    elif found.get("status"):
        state = f"marked {found['status'].lower()} in their library, with no log yet"
    else:
        state = "not in their library or diary"
    rating = f"they gave it {stars:g} stars" if stars else "no stars from them"
    if found.get("hearted"):
        rating += " and a heart"
    asked = "what they gave it" if plan.read == "gave" else "whether they have seen it"
    if plan.read == "gave":
        tell = "tell them what they gave it, plainly, though the card shows it" if stars else "tell them they haven't given it stars, plainly"
    else:
        tell = "tell them whether they have, plainly"
    return f"They asked {asked}. {name} is {state}; {rating}. {tell}."


def log_call(plan, memory, title, today, turn_id):
    """Return the log a plain message asks for, once the search names its film.

    None when the model should take over: a log of one they've logged may be a
    change to that log, and a number after the name may be a sequel's.
    """
    row = memory.rows.get(title) or {}
    seen = (row.get("user_state") or {}).get("diary_count")
    if seen and plan.log["again"]:
        # Stars on a film they have logged may be a change to that log, not another.
        return None
    if plan.log.get("number") and numbered(memory.rows.values(), plan.args["query"], plan.log["number"]):
        return None
    args = {"title": title}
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
