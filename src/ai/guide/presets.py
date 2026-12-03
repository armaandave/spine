"""What he says with no model: the line while a change waits, and its replies.

The card and the green check arrive right after the dry run, so his line then is picked
from a small hand-written set by what was assumed (the day, the title, nothing). His
real reaction is written at the same time by the voice model and said once it's saved.
"""

import zlib
from datetime import date, timedelta

from ai.guide import failures, replies
from ai.guide.replies import MAX_REPLIES, as_replies, fit
from lists.models import CustomList

NEVER_MIND = {"text": "never mind", "drop": True}
UNDO = {"text": "undo that"}
SAVED = ("done", "saved", "got it", "all yours")
DROPPED = ("ok, forgot it", "no worries", "never mind then")
CANT_SAVE = failures.CANT_SAVE
# The longest a list's name gets in one of his lines.
NAME_LIMIT = 28


def pick(options, seed):
    """Choose one of the options by the turn, so a line varies but never flickers."""
    return options[zlib.crc32(str(seed).encode()) % len(options)]


def day_words(day, today):
    """Say a day the way a friend would: "today", "yesterday", "saturday", "nov 9"."""
    gap = (today - day).days
    if gap == 0:
        return "today"
    if gap == 1:
        return "yesterday"
    if 0 < gap < 7:
        return f"{day:%A}".lower()
    return f"{day:%b} {day.day}".lower()


def tidy(name, limit=NAME_LIMIT):
    """Say a list's name in a line: lowercase, and cut at a word end when it is long."""
    name = " ".join((name or "").lower().split())
    if len(name) <= limit:
        return name
    return name[:limit].rsplit(" ", 1)[0] if " " in name[:limit] else name[:limit]


def number(value):
    """Return a number the way it's said: 70, not 70.0."""
    value = float(value)
    return str(int(value)) if value.is_integer() else str(value)


def log_line(outcomes, today, seed):
    """Say the log that waits: the day, and whether it is today by default."""
    first = outcomes[0]
    words = day_words(date.fromisoformat(first.args["date"]), today)
    if len(outcomes) > 1:
        return pick((f"all {len(outcomes)}, {words}?", f"{len(outcomes)} of them, {words}?"), seed)
    if first.call.get("assumed") and words == "today":
        return pick(("today, right?", "today?", "this one, today?", "watched it today?"), seed)
    return pick((f"{words}?", f"{words}, right?"), seed)


def status_line(args, seed):
    """Say the status move that waits."""
    status = str(args.get("status", "")).lower().replace(" ", "_")
    lines = {
        "dropped": ("drop it?", "done with it?"),
        "paused": ("pause it?", "take a break from it?"),
        "planning": ("put it on planning?", "save it for later?"),
        "in_progress": ("start it?", "so you're on it now?"),
        "completed": ("mark it done?", "finished it?"),
    }
    return pick(lines[status], seed) if status in lines else "this?"


# What he asks of several changes that aren't all logs.
BATCH_LINES = ("all of that?", "like this?")

# Lines that don't depend on what the change says.
FIXED_LINES = {
    "edit_log": ("change that log?", "fix it like this?"),
    "remove_from_list": ("take it off?", "off the list?"),
    "undo": ("take that back?", "undo it?"),
}


def waiting_line(outcomes, today, seed):
    """Return his line for a change that waits: short, lowercase, one thing to check."""
    first = outcomes[0]
    tool, args = first.tool, first.args
    if all(outcome.tool == "log" for outcome in outcomes):
        return log_line(outcomes, today, seed)
    if len(outcomes) > 1:
        return pick(BATCH_LINES, seed)
    if tool in FIXED_LINES:
        return pick(FIXED_LINES[tool], seed)
    says = {
        "update_progress": lambda: progress_line(args, seed),
        "set_status": lambda: status_line(args, seed),
        "rate": lambda: rating_line(args),
        "create_list": lambda: f"new list, {tidy(args.get('name'))}?",
        "add_to_list": lambda: list_line(args, seed),
        "move_in_list": lambda: f"put it at {args.get('position')}?",
    }
    return says.get(tool, lambda: "this?")()


# How far along a save says it is: the argument, and how it reads.
PROGRESS_LINES = (("pages", "page {}?"), ("chapter", "chapter {}?"), ("percent", "{}%?"), ("hours", "{} hours in?"))


def progress_line(args, seed):
    """Say the progress that waits: the episode, the page, the chapter, the percent."""
    episode = args.get("episode")
    if episode is not None:
        if args.get("catch_up"):
            return f"everything up to episode {episode}?"
        return pick((f"episode {episode}?", f"episode {episode}, right?"), seed)
    for key, text in PROGRESS_LINES:
        if args.get(key) is not None:
            return text.format(number(args[key]) if key in ("percent", "hours") else args[key])
    return "up to there?"


def rating_line(args):
    """Say the stars or heart that wait."""
    stars, heart = args.get("stars"), args.get("heart")
    if stars and heart:
        return f"{number(stars)} stars and a heart?"
    if stars:
        return f"{number(stars)} stars?"
    if stars is not None and float(stars) == 0:
        return "take the stars off?"
    return "heart it?" if heart else "take the heart off?"


def list_line(args, seed):
    """Say the list change that waits, with the list's own name."""
    name = tidy(CustomList.objects.filter(pk=args.get("list_id")).values_list("name", flat=True).first())
    position = args.get("position")
    if position == 1:
        return "first place, like that?"
    if position:
        return f"number {position} on {name}?" if name else f"number {position}?"
    return pick((f"add it to {name}?", f"put it on {name}?"), seed) if name else "add it?"


DIFFERENT_ONE = {"text": "a different one"}


def waiting_replies(outcomes, said, today, others=0):
    """Return the replies for a waiting change: what they'd fix, and never mind.

    A title he picked for them, out of several of the same name, offers "a different
    one" first. A log whose day was assumed offers yesterday; a log of "the weekend"
    offers the other day of it.
    """
    replies = [DIFFERENT_ONE] if others else []
    first = outcomes[0]
    if first.tool == "log" and len(outcomes) == 1:
        day = date.fromisoformat(first.args["date"])
        if "weekend" in said.lower() and day.weekday() in (5, 6):
            other = day + timedelta(days=1) if day.weekday() == 5 else day - timedelta(days=1)
            replies.append({"text": day_words(other, today)})
        elif first.call.get("assumed"):
            replies.append({"text": "yesterday"})
    return fit([*replies, NEVER_MIND])


def saved_replies(outcomes, media=None):
    """Return the replies after a save: undo when it can be put back, then what follows.

    What follows is in their words and about the title that was saved (``media``, its
    summary): more like it, the next episode, what to start next. A log with no stars
    offers to rate it.
    """
    undoable = outcomes and all(o.undoable and o.tool != "undo" for o in outcomes)
    first = outcomes[0] if outcomes else None
    follow = after_save(first, media or {}) if first is not None and len(outcomes) == 1 else []
    return fit([*([UNDO] if undoable else []), *as_replies(follow)][:MAX_REPLIES])


def after_save(first, media):
    """Return what they'd say after this one saved change, as plain texts."""
    tool, args = first.tool, first.args
    if tool == "create_list":
        return ["add something"]
    if not media:
        return []
    kind = replies.kind_of(media)
    more = replies.more_like(media)
    status = str(args.get("status", "")).lower()
    follow = {
        "log": ["rate it", more] if not args.get("stars") else [more],
        "edit_log": [more],
        "rate": [more],
        "update_progress": ["and the next one"] if kind in ("tv", "anime") else ["finished it"],
        "set_status": [more] if status == "completed" else [],
    }
    if tool == "set_status" and status in ("paused", "dropped"):
        return [replies.WHAT_NEXT.get(kind, "pick me something")]
    return follow.get(tool, [])


def weekday_back(today, name):
    """Return the most recent day with this weekday name before today, or None."""
    for gap in range(1, 8):
        day = today - timedelta(days=gap)
        if f"{day:%A}".lower() == name.lower():
            return day
    return None
