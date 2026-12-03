"""What he says with no model: the line while a change waits, and its replies.

The card and the green check arrive right after the dry run, so his line then is picked
from a small hand-written set by what was assumed (the day, the title, nothing). His
real reaction is written at the same time by the voice model and said once it's saved.
"""

import zlib
from datetime import date, timedelta

from ai.guide import days, failures, replies, voice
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
    return days.label(day, today)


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


def log_there(was, today):
    """Say the log that is there: "you logged it tuesday with a 4"."""
    stars = f" with a {number(was.stars)}" if was.stars else ""
    return f"you logged it {day_words(was.day, today)}{stars}"


def log_line(outcomes, today, seed, said="", *, was=True):
    """Say the log that waits: the day, and whether it is today by default.

    A title they have logged says so ("you logged it tuesday with a 4. another,
    yesterday?"), unless they said it was another time.
    """
    first = outcomes[0]
    day = date.fromisoformat(first.args["date"])
    words = day_words(day, today)
    if len(outcomes) > 1:
        return several_logs(outcomes, words, seed)
    if was and first.was is not None and first.was.logs and not days.ANOTHER_TIME.search(said):
        there = log_there(first.was, today)
        return f"{there} already. another one?" if day == first.was.day else f"{there}. another, {words}?"
    if first.call.get("assumed") and words == "today":
        return pick(("today, right?", "today?", "this one, today?", "watched it today?"), seed)
    return pick((f"{words}?", f"{words}, right?"), seed)


COUNT_WORDS = ("no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten")


def several_logs(outcomes, words, seed):
    """Say logs that wait together: "all three, 5 stars?" when they share the stars.

    The stars they gave each are what they would check, so they come first; the day
    comes with them only when it isn't today.
    """
    count = COUNT_WORDS[len(outcomes)] if len(outcomes) < len(COUNT_WORDS) else str(len(outcomes))
    every = "both" if len(outcomes) == 2 else f"all {count}"
    stars = {outcome.args.get("stars") for outcome in outcomes}
    if len(stars) == 1 and None not in stars and float(next(iter(stars))):
        value = float(next(iter(stars)))
        said = f"{number(value)} {'star' if value == 1 else 'stars'}"
        return f"{every}, {said}?" if words == "today" else f"{every}, {said}, {words}?"
    return pick((f"{every}, {words}?", f"{count} of them, {words}?"), seed)


# What a title's status is called when it is what it has now.
STATUS_WAS = {
    "planning": "its on your planning",
    "in_progress": "you're in the middle of it",
    "paused": "you paused it",
    "dropped": "you dropped it",
    "completed": "you finished it",
}


def status_key(status):
    """Return a status as the tools spell it: "In progress" is "in_progress"."""
    return str(status or "").lower().replace(" ", "_")


def status_line(args, seed, was=None):
    """Say the status move that waits, with the status it has now when it has one."""
    status = status_key(args.get("status"))
    lines = {
        "dropped": ("drop it?", "done with it?"),
        "paused": ("pause it?", "take a break from it?"),
        "planning": ("put it on planning?", "save it for later?"),
        "in_progress": ("start it?", "so you're on it now?"),
        "completed": ("mark it done?", "finished it?"),
    }
    ask = pick(lines[status], seed) if status in lines else "this?"
    now = status_key(was.status) if was is not None else ""
    if now in STATUS_WAS and now != status:
        return f"{STATUS_WAS[now]}. {ask}"
    return ask


# What he asks of several changes that aren't all logs.
BATCH_LINES = ("all of that?", "like this?")

# Lines that don't depend on what the change says.
FIXED_LINES = {
    "edit_log": ("change that log?", "fix it like this?"),
    "remove_from_list": ("take it off?", "off the list?"),
    "undo": ("take that back?", "undo it?"),
}


def waiting_line(outcomes, today, seed, said=""):
    """Return his line for a change that waits: short, lowercase, one thing to check.

    A change to something that is there says what it was ("you logged it tuesday with
    a 4. make it a 4.5?"), unless that doesn't fit the two lines of the dialogue box.
    """
    line = told(outcomes, today, seed, said, was=True)
    return line if voice.lines_in(line) <= voice.SHORT_LINES else told(outcomes, today, seed, said, was=False)


def told(outcomes, today, seed, said, *, was):
    """Say the change that waits, with what it was when ``was`` and it is known."""
    first = outcomes[0]
    tool, args = first.tool, first.args
    there = first.was if was and len(outcomes) == 1 else None
    if all(outcome.tool == "log" for outcome in outcomes):
        return log_line(outcomes, today, seed, said, was=was)
    if len(outcomes) > 1:
        return ticks_line(outcomes) or pick(BATCH_LINES, seed)
    if tool == "edit_log" and there is not None and there.day is not None:
        return edit_line(args, there, today)
    if tool in FIXED_LINES:
        return pick(FIXED_LINES[tool], seed)
    says = {
        "update_progress": lambda: progress_line(args, seed, there),
        "set_status": lambda: status_line(args, seed, there),
        "rate": lambda: rating_line(args, there),
        "create_list": lambda: f"new list, {tidy(args.get('name'))}?",
        "add_to_list": lambda: list_line(args, seed),
        "move_in_list": lambda: move_line(args, there),
    }
    return says.get(tool, lambda: "this?")()


# The most changes to a log that a line says one by one.
MOST_ASKS = 2


def edit_line(args, was, today):
    """Say an edit of a log, and the log that is there.

    "you logged it tuesday with a 4. make it a 4.5?" names the day and the stars it
    has now, then what changes.
    """
    asks, stars = [], args.get("stars")
    if stars is not None and float(stars) != (was.stars or 0):
        asks.append("take the stars off" if float(stars) == 0 else f"make it a {number(stars)}")
    if "heart" in args and bool(args["heart"]) != was.hearted:
        asks.append("add a heart" if args["heart"] else "take the heart off")
    if args.get("date") and date.fromisoformat(args["date"]) != was.day:
        asks.append(f"move it to {day_words(date.fromisoformat(args['date']), today)}")
    if args.get("rewatch"):
        asks.append("mark it a rewatch")
    there = log_there(was, today)
    if not asks:
        # Something more than the stars, a heart or the day changes, or nothing does.
        more = set(args) - {"log_id", "stars", "heart", "date"}
        return f"{there}. change it?" if more else f"{there}, already like that. keep it?"
    line = f"{there}. {' and '.join(asks)}?"
    fits = len(asks) <= MOST_ASKS and voice.lines_in(line) <= voice.SHORT_LINES
    return line if fits else f"{there}. change it?"


# How far along a save says it is: the argument, and how it reads.
PROGRESS_LINES = (("pages", "page {}?"), ("chapter", "chapter {}?"), ("percent", "{}%?"), ("hours", "{} hours in?"))


def progress_line(args, seed, was=None):
    """Say the progress that waits: the episode, the page, the chapter, the percent.

    An episode is just the episode: where they are is the bar's to show, not "4/62".
    """
    episode = args.get("episode")
    if episode is not None:
        if args.get("catch_up"):
            season = args.get("season")
            return f"everything up to {f'season {season}, ' if season and season > 1 else ''}episode {episode}?"
        return pick((f"episode {episode}?", f"episode {episode}, right?"), seed)
    now = f"you're at {was.progress}. " if was is not None and was.progress else ""
    for key, text in PROGRESS_LINES:
        if args.get(key) is not None:
            return now + text.format(number(args[key]) if key in ("percent", "hours") else args[key])
    return f"{now}up to there?"


# How many episodes a line says in words.
COUNT_WORDS = ("", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten")


def ticks_line(outcomes):
    """Say several episodes of one title ticked together, or "" when it is none.

    "two more, up to 6?": how many, and the one they reach.
    """
    args = [outcome.args for outcome in outcomes]
    if not all(outcome.tool == "update_progress" and not call.get("catch_up") and call.get("episode") is not None for outcome, call in zip(outcomes, args, strict=True)):
        return ""
    if len({call.get("title") for call in args}) != 1:
        return ""
    count, last = len(args), args[-1]
    more = COUNT_WORDS[count] if count < len(COUNT_WORDS) else str(count)
    first_season = args[0].get("season")
    where = f"season {last['season']} episode {last['episode']}" if last.get("season") not in (None, first_season) else str(last["episode"])
    return f"{more} more, up to {where}?"


def rating_line(args, was=None):
    """Say the stars or heart that wait, and the stars they have now if they change."""
    stars, heart = args.get("stars"), args.get("heart")
    now = f"you gave it a {number(was.stars)}. " if was is not None and was.stars and stars is not None and float(stars) != was.stars else ""
    if stars and heart:
        return f"{now}make it a {number(stars)} with a heart?" if now else f"{number(stars)} stars and a heart?"
    if stars:
        return f"{now}make it a {number(stars)}?" if now else f"{number(stars)} stars?"
    if stars is not None and float(stars) == 0:
        return f"{now}take the stars off?"
    return "heart it?" if heart else "take the heart off?"


def move_line(args, was=None):
    """Say the move on a list that waits, and the place the title has now."""
    now = f"its number {was.place} now. " if was is not None and was.place else ""
    return f"{now}put it at {args.get('position')}?"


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
EDIT_OLD = {"text": "edit the old one"}


def new_log_words(said):
    """Say that it is a new log, with the day they named when it fits one chip."""
    words = days.phrase(said)
    options = [f"new log, {words}", f"log {words}"] if words else []
    return next(text for text in [*options, "new log"] if len(text) <= replies.MAX_LENGTH)


def waiting_replies(outcomes, said, today, others=0):
    """Return the replies for a waiting change: what they'd fix, and never mind.

    A log of a title they have logged offers to edit the old one, and an edit of a log
    offers a new log (the day they named): the other way their words may be read is
    the first reply. A title he picked for them, out of several of the same name,
    offers "a different one" next. A log whose day was assumed offers yesterday; a log
    of "the weekend" offers the other day of it. What doesn't fit the row is left out.
    """
    reading, rest = [], []
    first = outcomes[0]
    if first.tool == "edit_log" and len(outcomes) == 1 and first.was is not None:
        reading.append({"text": new_log_words(said)})
    if first.tool == "log" and len(outcomes) == 1:
        if first.was is not None and first.was.logs and not days.ANOTHER_TIME.search(said):
            reading.append(EDIT_OLD)
        day = date.fromisoformat(first.args["date"])
        if "weekend" in said.lower() and day.weekday() in (5, 6):
            other = day + timedelta(days=1) if day.weekday() == 5 else day - timedelta(days=1)
            rest.append({"text": day_words(other, today)})
        elif first.call.get("assumed"):
            rest.append({"text": "yesterday"})
    return fit([*reading, *([DIFFERENT_ONE] if others else []), *rest, NEVER_MIND])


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
