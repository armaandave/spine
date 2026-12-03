"""His line under each suggestion: a true one for every poster, then a better one.

The posters go out with a line under each already, made from what the app holds of the
title: why it was picked, who made it, how long it is, which of the people they follow
have it, when it came out. A title with nothing true to say of it gets his honest own
("too new for me. you go first"), never a blank, so the box on the stage never keeps
the line of another poster. At the same moment one call to his voice starts for every
title of the set, while his own words are written beside it. When both are done a
second view goes out with his line for each title the call wrote one for: one thing
he'd say holding that title out, about eight words, true, with no number in it. A call
that fails, or doesn't come in time, leaves the posters as they went out.
"""

import json
import logging
import re
from time import monotonic
from types import SimpleNamespace

from django.conf import settings

from ai import model_api
from ai.guide import facts, notes, picks, steer, voice
from api.services import activity
from app.models import ItemCredit

logger = logging.getLogger(__name__)

# Seconds the call has, from the moment the posters go out; and the most the turn waits
# for it after his own line is done.
CALL_TIME = 6.0
JOIN_WAIT = 1.0
# Six short lines in json, with room for the thinking the voice does first.
TOKENS = 700
# How long the pages of titles that came with no overview are waited for, in seconds.
PAGE_WAIT = 0.8
# What a line is: about eight words, about forty characters; never more than this.
MOST_WORDS = 10
MOST_CHARS = 56
# What the voice is asked, after what they said: how to write the lines, what to send.
ASK = (
    "they're looking at these suggestions, and as each poster comes to the front you say one line about it, the way "
    "a shopkeeper holds a thing out to you. at most 7 words and under 40 characters: one phrase, never a second "
    "sentence. the one specific true thing that makes it worth putting on: a character, a place, the feel of it, "
    "what it does to you. put the title's name in when it fits, or a character's. true things only: what its facts "
    "and overview say, or what you're really sure of about a title you know well. never a scene, what happens in it "
    "or where anyone ends up (they spoil, and you misremember them), never a word that fits "
    "anything ('loud', 'serious', 'tense', 'a great pick'), never what kind of title it is, never the overview said "
    "back, no numbers, and nothing about what they did with this title or how long it has waited. a title too "
    "new for you gets one true thing out of its facts or overview, said your way: who made it, how long it is, who "
    "of the people they follow has it, who made the title they rated, where it stands in this week's charts, a "
    "character or the place. when it has none of those, say so honestly and as yourself, short, like 'too new for "
    "me. you go first', and never the same words for two titles. the first title is the one he names out loud, so "
    "it gets a real line from its facts or overview, never the honest one. every title gets a line. these show "
    "the feel and the length, not the words: 'the sisters in arcane carry the whole thing', "
    "'hades makes dying feel like progress', 'same director as the heat you loved'. write the apostrophes in "
    'contractions (it\'s, don\'t). answer with json only, one entry for each title in this order: {"lines": ["...", "..."]}'
)
# What each title is told with: whether he knows it, which decides what he may say.
KNOWS = "you may know it: say what you're sure of, or what its facts and overview say"
TOO_NEW = "too new for you to know: only what its facts and overview say"
NOTHING = ("null", "none", "n/a", "")
JSON = re.compile(r"\{.*\}", re.DOTALL)
# What a poster says when nothing true is known of its title, in his own words: a
# different one beside each other. Each is a line the checks on his lines let through.
OWN = (
    "too new for me. you go first",
    "no read on this one yet. you go first",
    "i haven't seen it yet. you go first",
    "too fresh for me to say. you go first",
    "can't vouch for it yet. you go first",
    "new one to me too. tell me after",
)
# How a title's year is said, one way for each poster that has nothing else.
YEAR = ("from {}", "a {} one", "out in {}")
# How who made a title is said, by what they did.
MADE = {"director": "directed by {}", "creator": "created by {}", "author": "by {}", "artist": "by {}"}
# The most of a first name said, and of the people who have a title.
FIRST_NAME = 12


def first_name(person):
    """Return the first word of someone's name as he'd say it: lowercase, and short."""
    return ((person["display_name"] or person["username"]).split() or [person["username"]])[0][:FIRST_NAME].lower()


def friends_of(user, items):
    """Return {item id: who of the people they follow has it, in words}.

    Whoever the title's own page lists: a diary entry, a mark, a place on a shelf.
    """
    rows = activity.friends_on_results(user, [{"ref": {"item_id": item.pk}} for item in items], shown=2)
    said = {}
    for item, row in zip(items, rows, strict=True):
        found = row.get("friends") or {}
        names = [first_name(person) for person in found.get("people") or []]
        if not names:
            continue
        if found["count"] > len(names):
            said[item.pk] = f"{', '.join(names)} and others have it"
        else:
            said[item.pk] = f"{' and '.join(names)} {'have' if len(names) > 1 else 'has'} it"
    return said


def length_of(item):
    """Say how long a title is, from what its provider gave, or say nothing."""
    if item.media_type == "movie" and item.runtime_minutes:
        words = f"runs {picks.length_words(item.runtime_minutes)}"
        return words if len(words) <= picks.REASON_WIDTH else ""
    if item.media_type == "book" and item.total_pages:
        return next((words for _, words in picks.length_reason("book", round(item.total_pages * picks.PAGE_MINUTES))), "")
    return ""


def facts_of(user, chosen):
    """Return what is true of each picked title in plain words, best first.

    The reasons the app found for it, who made it, how long it is, and which of the
    people they follow have it: read from the database, nothing asked of a provider.
    A title it can say nothing of gets an empty list, and his honest own line.
    """
    items = [pick.item for pick in chosen]
    try:
        makers = {}
        for credit in ItemCredit.objects.filter(item__in=items, role__in=facts.MAKER_ROLES).order_by("order"):
            makers.setdefault(credit.item_id, credit)
        friends = friends_of(user, items)
    except Exception:  # what is known of a title is a nicety: the turn goes on without it.
        logger.exception("The facts for the lines under the suggestions failed")
        makers, friends = {}, {}
    found = []
    for pick in chosen:
        item = pick.item
        credit = makers.get(item.pk)
        options = [*pick.reasons, *pick.also]
        options += [MADE[credit.role].format(credit.name.lower())] if credit and credit.role in MADE else []
        options += [friends[item.pk]] if item.pk in friends else []
        options.append(length_of(item))
        found.append(list(dict.fromkeys(words for words in options if words)))
    return found


def first_lines(view, found=None):
    """Return the view as the posters first go out: a line under each, no two the same.

    The first of what is true of a title that no poster before has said; for a title he
    knows, when nothing is, its year. A title too new for him and with nothing true to
    say of it gets his honest own words, a different way beside each other.
    """
    rows = view["suggestions"]
    found = found if found is not None else [[row.get("why") or ""] for row in rows]
    lines = []
    for number, (row, options) in enumerate(zip(rows, found, strict=True)):
        media = row["media"]
        year = media.get("year")
        # The first poster is the one he names: it says its year before it is new.
        yearly = [form.format(year) for form in YEAR] if year and (number == 0 or notes.knows(media)) else []
        own = (media.get("ref") or {}).get("item_id") or number
        honest = [OWN[(own + step) % len(OWN)] for step in range(len(OWN))]
        lines.append(next(words for words in [*options, *yearly, *honest] if words and words not in lines))
    return {**view, "suggestions": [{**row, "why": line} for row, line in zip(rows, lines, strict=True)]}


def messages_for(rows, said):
    """Return the voice's messages for the lines: what they said, then the titles."""
    titles = []
    for number, (media, options) in enumerate(rows, 1):
        knows = KNOWS if notes.knows(media) else TOO_NEW
        known = f" facts, the first is why it was picked: {'; '.join(options)}." if options else ""
        titles.append(f"{number}. {notes.about_title(media)}. {knows}.{known}")
    note = f"{ASK}\n" + "\n".join(titles)
    return voice.messages_for([], said, note)


def lines_in(text, count):
    """Return what the voice answered as ``count`` lines, each text or None."""
    found = JSON.search(text or "")
    try:
        lines = json.loads(found.group()).get("lines") if found else None
    except (ValueError, AttributeError):
        lines = None
    lines = lines if isinstance(lines, list) else []
    return (lines + [None] * count)[:count]


def settle(text, media, names, allowed):
    """Return his line for a title as he'd text it, or None when it isn't right.

    It has to be short, say no number the title's own name doesn't, no stock praise, and
    nothing about the task, and name any title as the app writes it. A line that fails
    isn't mended or cut: that poster keeps the line it went out with.
    """
    if not isinstance(text, str):
        return None
    line = voice.clean(text, allowed).rstrip(".")
    name = notes.title_of(media).lower()
    if line in NOTHING or line == name:
        return None
    if len(line.split()) > MOST_WORDS or len(line) > MOST_CHARS:
        return None
    if voice.invented_numbers(line, name) or voice.generic(line) or voice.about_the_task(line):
        return None
    return None if voice.misnamed(line, names) else line


def lines_for(rows, said=""):
    """Return his line for each of these (media, facts) titles, None for no line.

    One call to his voice for all of them. Whatever goes wrong, the answer is no lines.
    """
    try:
        text = ask(messages_for(rows, said))
        names = [notes.title_of(media) for media, _ in rows]
        allowed = voice.marks_in(said, *names, *(notes.about_title(media) for media, _ in rows), *(words for _, options in rows for words in options))
        written = lines_in(text, len(rows))
        lines = [settle(line, media, names, allowed) for line, (media, _) in zip(written, rows, strict=True)]
    except Exception:  # lines that can't be written leave the posters as they went out.
        logger.exception("The lines under the suggestions failed")
        return [None] * len(rows)
    return lines


def ask(messages):
    """Ask the voice for the lines; return what it wrote, or "" when it wrote none.

    The voice is tried first; when it can't answer at all (its rate limit, an outage)
    the tool model writes them in the time that is left.
    """
    deadline = monotonic() + CALL_TIME
    for name in (settings.AI_VOICE_MODEL, settings.AI_MODEL):
        stream = model_api.stream(
            messages,
            None,
            model=name,
            client=model_api.warm_client(),
            deadline=deadline,
            max_tokens=TOKENS,
            reasoning=voice.EFFORT if name == settings.AI_VOICE_MODEL else voice.FALLBACK_EFFORT,
            usage={"include": True},
        )
        try:
            reply = model_api.collect(stream)
        except model_api.ModelError:
            continue
        if reply.finish != "length":
            return reply.text
    return ""


def told(rows):
    """Return the rows with what each title's page says it is about, where none came.

    The posters are out and his own words are being written: in that time the pages of
    the titles that came with no overview are read, and a moment waited for. A title
    whose page isn't in time is left as it was.
    """
    refs = {}
    for number, (media, _) in enumerate(rows):
        ref = media.get("ref") or {}
        if not media.get("overview") and all(ref.get(key) for key in ("source", "media_type", "media_id")):
            refs[number] = SimpleNamespace(source=ref["source"], media_type=ref["media_type"], media_id=ref["media_id"])
    for ref in refs.values():
        picks.detail(ref)
    until = monotonic() + PAGE_WAIT
    told_rows = list(rows)
    for number, ref in refs.items():
        if text := picks.synopsis_of(picks.detail(ref, until - monotonic())):
            told_rows[number] = ({**rows[number][0], "overview": text}, rows[number][1])
    return told_rows


def lines_after_pages(rows, said):
    """Return his line for each title, once the pages that say what they are are in."""
    return lines_for(told(rows), said)


def begin(view, said="", found=None):
    """Start writing his lines for a suggestion's titles, beside his own line."""
    found = found if found is not None else [[row.get("why") or ""] for row in view["suggestions"]]
    rows = [(row["media"], options) for row, options in zip(view["suggestions"], found, strict=True)]
    return steer.POOL.submit(lines_after_pages, rows, said)


def end(later, view):
    """Return the view with his lines in it, waiting a moment more if need be.

    A title he wrote no line for, or one that says what another poster's line says,
    keeps the line it went out with.
    """
    try:
        lines = later.result(timeout=JOIN_WAIT)
    except TimeoutError:  # lines that aren't there in time leave the posters as they were.
        lines = []
    rows = view["suggestions"]
    lines = lines or [None] * len(rows)
    said = [row["why"] for row in rows]
    for number, line in enumerate(lines):
        others = {words for place, words in enumerate(said) if place != number}
        if line and line not in others:
            said[number] = line
    return {**view, "suggestions": [{**row, "why": line} for row, line in zip(rows, said, strict=True)]}
