"""What he says with no model: the line while a change waits, and its replies.

The card and the green check arrive right after the dry run, so his line then is picked
from a small hand-written set by what was assumed (the day, the title, nothing). His
real reaction is written at the same time by the voice model and said once it's saved.
"""

import zlib
from datetime import date, timedelta

from ai import tools
from ai.guide import days, replies, steps, voice
from ai.guide.replies import MAX_REPLIES, as_replies, fit
from lists.models import CustomList

NEVER_MIND = {"text": "never mind", "drop": True}
UNDO = {"text": "undo that"}
# Asks for what the card that was saved had no room for.
REST = {"text": "and the rest"}
# Said at the check when his reaction isn't written yet: never a receipt ("done", "got
# it"), which the card already is, and always true of what the check did. It kept
# something, logged it, took a change back, or took something off.
KEPT = ("it's in. i'll keep it safe", "tucked in", "kept it. it's safe with me")
LOGGED = (*KEPT, "it's in the diary now")
UNDONE = ("back how it was", "ok, that never happened", "like it never happened")
TAKEN_OFF = ("off it goes", "ok, out it goes")
# Any of them, which his reaction takes the place of when it comes after the check.
SAVED = (*LOGGED, *UNDONE, *TAKEN_OFF)
DROPPED = ("ok, forgot it", "no worries", "never mind then")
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
        return several_logs(outcomes, words if len({outcome.args["date"] for outcome in outcomes}) == 1 else "", seed)
    if was and first.was is not None and first.was.logs and not days.ANOTHER_TIME.search(said):
        there = log_there(first.was, today)
        return f"{there} already. another one?" if day == first.was.day else f"{there}. another, {words}?"
    if first.call.get("assumed") and words == "today":
        return pick(("today, right?", "today?", "this one, today?", "watched it today?"), seed)
    return pick((f"{words}?", f"{words}, right?"), seed)


COUNT_WORDS = ("no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten")


def count_words(count):
    """Say how many there are: "three", "12"."""
    return COUNT_WORDS[count] if count < len(COUNT_WORDS) else str(count)


def every_one(count):
    """Say all of them together: "both", "all three", "all 12"."""
    return "both" if count == 2 else f"all {count_words(count)}"


def several_logs(outcomes, words, seed):
    """Say logs that wait together: "all three, 5 stars?" when they share the stars.

    The stars they gave each are what they would check, so they come first; the day
    (``words``, "" when they don't share it) comes with them only when it isn't today.
    """
    every = every_one(len(outcomes))
    stars = {outcome.args.get("stars") for outcome in outcomes}
    if len(stars) == 1 and None not in stars and float(next(iter(stars))):
        value = float(next(iter(stars)))
        said = f"{number(value)} {'star' if value == 1 else 'stars'}"
        return f"{every}, {said}?" if words in ("", "today") else f"{every}, {said}, {words}?"
    if not words:
        return f"{every} of them?"
    return pick((f"{every}, {words}?", f"{count_words(len(outcomes))} of them, {words}?"), seed)


# What has to be the same for one line to say a change to several titles.
SHARED = ("status", "stars", "heart", "list_id", "position")


def sets_line(outcomes, seed):
    """Say one change made to several titles ("pause both?"), or "" for any other."""
    first = outcomes[0]
    asks = {
        "undo": lambda: "take it back?",
        "rate": lambda: rating_line(first.args),
        "set_status": lambda: status_line(first.args, seed),
        "add_to_list": lambda: list_line(first.args, seed),
        "remove_from_list": lambda: "take it off?",
    }
    if len({(outcome.tool, *map(outcome.args.get, SHARED)) for outcome in outcomes}) > 1 or first.tool not in asks:
        return ""
    line, every = asks[first.tool](), every_one(len(outcomes))
    return line.replace(" it", f" {every}", 1) if " it" in line else f"{every}, {line}"


# What a title's status is called when it is what it has now.
STATUS_WAS = {
    "planning": "it's on your planning",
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


def star_words(stars):
    """Say stars the way a person gives them: "4 stars", "1 star"."""
    return f"{number(stars)} {'star' if float(stars) == 1 else 'stars'}"


def card_before(turn):
    """Return the calls of the card this turn's message took down, or [].

    A message that comes while a card waits drops it and puts up another ("4 stars",
    then "and i loved it"). A card they tapped "never mind" on was dropped for good, and
    is not the one this turn corrects.
    """
    from ai.models import Turn  # noqa: PLC0415

    before = Turn.objects.filter(chat_id=turn.chat_id, pk__lt=turn.pk).order_by("-pk").first()
    if before is None or before.state != Turn.DROPPED or before.line in DROPPED:
        return []
    return before.calls or []


def corrected_line(before, outcomes, today):
    """Say what they changed on the card that was up, or "" when this isn't that.

    The new card is about what just changed ("now with a heart?", "4 stars and a
    heart?"), never the log that is already saved, which the card before it said: it is
    a log of the same title, and what differs is its stars, its heart or its day.
    """
    if len(before) != 1 or len(outcomes) != 1:
        return ""
    old, new = before[0], outcomes[0]
    if old.get("tool") != "log" or new.tool != "log" or str(old["args"].get("title")).lower() != str(new.args.get("title")).lower():
        return ""
    then, now = old["args"], new.args
    stars, hearted = now.get("stars"), bool(now.get("heart")) and not then.get("heart")
    rated = bool(stars) and stars != then.get("stars")
    if rated and hearted:
        line = f"make it a {number(stars)} with a heart" if then.get("stars") else f"{star_words(stars)} and a heart"
    elif rated:
        line = f"make it a {number(stars)}" if then.get("stars") else star_words(stars)
    else:
        line = "now with a heart" if hearted else ""
    if now.get("date") != then.get("date"):
        words = day_words(date.fromisoformat(now["date"]), today)
        line = f"{line}, {words}" if line else words
    return f"{line}?" if line else ""


def waiting_line(outcomes, today, seed, said="", *, later=False, instead_of="", before=None):
    """Return his line for a change that waits: short, lowercase, one thing to check.

    A change to something that is there says what it was ("you logged it tuesday with
    a 4. make it a 4.5?"), unless that doesn't fit the two lines of the dialogue box.
    A card that replaces another (``before``, its calls) says what changed from it
    instead. What the card doesn't show is said: what is taken back for it
    (``instead_of``), and that there is more to come (``later``).
    """
    if instead_of:
        line = f"take {instead_of.lower()} back, this instead?"
        return line if voice.lines_in(line) <= voice.SHORT_LINES else "take that back, this instead?"
    rest = " then the rest." if later else ""
    line = (
        corrected_line(before or [], outcomes, today)
        or (sets_line(outcomes, seed) if len(outcomes) > 1 else "")
        or told(outcomes, today, seed, said, was=True)
    )
    if voice.lines_in(line + rest) > voice.SHORT_LINES:
        line = told(outcomes, today, seed, said, was=False)
    return line + rest


# Before his line for a card that is up again: what it was made from is no longer so.
CHANGED = "wait, that changed."


def changed_line(line):
    """Return his line for a card up again: that something changed, when it fits."""
    whole = f"{CHANGED} {line}"
    return whole if voice.lines_in(whole) <= voice.SHORT_LINES else line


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
        "update_progress": lambda: progress_line(first, seed, was=was),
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


# How each kind of progress is said: where they are asked to go, and a place alone.
PROGRESS_LINES = {
    "pages": ("page {}", "{}"),
    "chapter": ("chapter {}", "chapter {}"),
    "percent": ("{}%", "{}%"),
    "hours": ("{} hours in", "{} hours"),
}


def episode_words(args):
    """Say an episode: "episode 3", or "s2 e3" once its season isn't the first.

    A later season's episode 3 means nothing alone: which season it is can't be seen.
    """
    season = args.get("season")
    if isinstance(season, int) and season > 1:
        return f"s{season} e{args['episode']}"
    return f"episode {args['episode']}"


def progress_line(outcome, seed, *, was=True):
    """Say the progress that waits: the episode, the page, the issue, the percent.

    An episode is just the episode: where they are is the bar's to show, not "4/62".
    Going back says where they were, as a person would: "you were on 200. back to 120?".
    """
    args = outcome.args
    episode = args.get("episode")
    if episode is not None:
        if args.get("catch_up"):
            season = args.get("season")
            return f"everything up to {f'season {season}, ' if season and season > 1 else ''}episode {episode}?"
        at = episode_words(args)
        return pick((f"{at}?", f"{at}, right?"), seed)
    key = next((key for key in PROGRESS_LINES if args.get(key) is not None), None)
    if key is None:
        return "up to there?"
    forward, place = PROGRESS_LINES[key]
    if key == "chapter" and tools.parse_title(args["title"])[1] == "comic":
        forward = place = "issue {}"
    start = steps.back_from(outcome.steps, key) if was else None
    if start is None:
        return f"{forward.format(number(args[key]))}?"
    return f"you were on {place.format(number(start))}. back to {place.format(number(args[key]))}?"


def ticks_line(outcomes):
    """Say several episodes, chapters or issues of one title ticked together, or "".

    "two more, up to 6?": how many, and the one they reach, with its season ("up to
    s2 e3?") whenever that isn't the first; a book's parts say what they are ("up to
    issue 9?").
    """
    args = [outcome.args for outcome in outcomes]
    if not all(outcome.tool == "update_progress" and not call.get("catch_up") for outcome, call in zip(outcomes, args, strict=True)):
        return ""
    if len({call.get("title") for call in args}) != 1:
        return ""
    last = args[-1]
    if all(call.get("episode") is not None for call in args):
        where = episode_words(last).removeprefix("episode ")
    elif all(call.get("chapter") is not None for call in args):
        where = f"{'issue' if tools.parse_title(last['title'])[1] == 'comic' else 'chapter'} {number(last['chapter'])}"
    else:
        return ""
    return f"{count_words(len(args))} more, up to {where}?"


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
    now = f"it's number {was.place} now. " if was is not None and was.place else ""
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


def new_log_words(said, title):
    """Say that it is a new log, with the day they named when it fits one chip.

    A day in the title's own name ("freaky friday") isn't one they named.
    """
    words = days.phrase(days.without_name(said, title))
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
        reading.append({"text": new_log_words(said, first.was.name)})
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


def saved_line(outcomes, seed):
    """Say something true of what the check did, until his own reaction is there."""
    fitting = {lines_for(outcome) for outcome in outcomes}
    return pick(fitting.pop() if len(fitting) == 1 else KEPT, seed)


def lines_for(outcome):
    """Return the lines that are true of one change once it's made."""
    tool, args = outcome.tool, outcome.args
    dropped = tool == "set_status" and status_key(args.get("status")) == "dropped"
    unrated = tool == "rate" and not args.get("stars") and not args.get("heart")
    if tool == "remove_from_list" or dropped or unrated:
        return TAKEN_OFF
    return {"log": LOGGED, "undo": UNDONE}.get(tool, KEPT)


def saved_replies(outcomes, media=None, *, later=False):
    """Return the replies after a save: undo when it can be put back, then what follows.

    The rest of what they asked comes first when the card had no room for it
    (``later``). What follows is in their words and about the title that was saved
    (``media``, its summary): more like it, the next episode, what to start next. A log
    with no stars offers to rate it.
    """
    undoable = outcomes and all(o.undoable and o.tool != "undo" for o in outcomes)
    # Several episodes of one show are one thing saved, as one log is.
    one = len(outcomes) == 1 or ticks_line(outcomes)
    follow = after_save(outcomes[0], media or {}) if one else []
    return fit([*([REST] if later else []), *([UNDO] if undoable else []), *as_replies(follow)][:MAX_REPLIES])


def after_save(first, media):
    """Return what they'd say after the one thing this change saved, as plain texts."""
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
