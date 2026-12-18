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
# for it after his own line is done. By then the posters and his words are up, so nobody
# waits on it, and a set whose lines were a moment late kept "from 2018" under each.
CALL_TIME = 6.0
JOIN_WAIT = 2.5
# Six short lines in json, with room for the thinking the voice does first.
TOKENS = 700
# How long the pages of titles that came with no overview are waited for, in seconds.
PAGE_WAIT = 0.8
# What a line is: about eight words, about forty characters; never more than this.
MOST_WORDS = 10
MOST_CHARS = 60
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
    "character or the place. when it has none of those, say so honestly and as yourself, short, in your own words "
    "(that it's new to you, or that you don't know it, and they should say how it is), and mark it by answering "
    '{"honest": "..."} in place of a string: never the same words for two titles. the first title is the one he '
    "names out loud, so it is never honest: one thing in its facts or overview is enough. every line is about its "
    "own title only: never the name, the maker or the characters of another one on the list. write the "
    "apostrophes in contractions (it's, don't). answer with json only, one entry for each title in this order: "
    '{"lines": ["...", {"honest": "..."}, null]}'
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
    "don't know this one yet. you go first",
    "too fresh for me to say. you go first",
    "can't vouch for it yet. you go first",
    "new one to me too. tell me after",
)
# How a title's year is said, one way for each poster that has nothing else.
YEAR = ("from {}", "a {} one", "out in {}")
# How who made a title is said, by what they did.
MADE = {"director": "directed by {}", "creator": "created by {}", "author": "by {}", "artist": "by {}"}
# Where a provider's page says who made a title: its key in the details, and how said.
MAKERS = {
    "movie": ("director", "directed by {}"),
    "tv": ("creators", "created by {}"),
    "music": ("artist", "by {}"),
    "book": ("authors", "by {}"),
    "manga": ("authors", "by {}"),
    "anime": ("studios", "from {}"),
    "comic": ("publisher", "from {}"),
}
# The longest a fact is, in characters, to be a line under a poster.
FACT_WIDTH = 40
# How long a one-word title is to count as named in a line, not just said.
LONG_WORD = 9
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


class Honest(str):  # noqa: SLOT000 - a marker on a line, nothing more.
    """A line he wrote to say he has nothing true to say of a title, as himself."""


def page_facts(kind, page):
    """Return who made a title, as its provider's page says it, in plain words."""
    key, how = MAKERS.get(kind, (None, ""))
    value = ((page or {}).get("details") or {}).get(key)
    names = [entry.get("name") if isinstance(entry, dict) else entry for entry in (value if isinstance(value, list) else [value])]
    names = [name.strip() for name in names if isinstance(name, str) and name.strip()]
    words = how.format(names[0].lower()) if names else ""
    return [words] if words and len(words) <= FACT_WIDTH else []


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
    A title it can say nothing of gets an empty list, and his honest own line. A title
    is never said by its mood ("serious"), which fits any.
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
        options = [] if pick.because == picks.MOOD else list(pick.reasons)
        options += [words for kind, words in pick.also if kind != picks.MOOD]
        options += [MADE[credit.role].format(credit.name.lower())] if credit and credit.role in MADE else []
        options += page_facts(item.media_type, picks.detail(item))
        options += [friends[item.pk]] if item.pk in friends else []
        options.append(length_of(item))
        options += ["on your planning"] if pick.source == picks.SHELF else []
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


def entry_of(line):
    """Return one entry of the answer: ``Honest`` for his marker, however it came.

    A string that is json itself (the marker wrapped in quotes) is read as that json:
    json is never a line, so one that isn't the marker is none.
    """
    if isinstance(line, str) and line.lstrip().startswith("{"):
        try:
            line = json.loads(line)
        except ValueError:
            return None
    if isinstance(line, dict) and isinstance(line.get("honest"), str):
        return Honest(line["honest"])
    return line


def lines_in(text, count):
    """Return what the voice answered as ``count`` lines: text, ``Honest`` or None."""
    found = JSON.search(text or "")
    try:
        lines = json.loads(found.group()).get("lines") if found else None
    except (ValueError, AttributeError):
        lines = None
    lines = lines if isinstance(lines, list) else []
    lines = [entry_of(line) for line in lines]
    return (lines + [None] * count)[:count]


def main_name(name):
    """Return the part of a title's name a line says: "night eaters" for its whole."""
    return re.split(r"\s*[:,\u2013\u2014]\s*", voice.written_name(name))[0].strip()


def names_another(line, name, names):
    """Return whether a line says the name of another title of the set.

    A line under one poster that names a different one is that one's: a model that
    lost its place wrote it. One short word is a word he may say of this title (close,
    steps), and a name that holds this one's, or is held by it, is the same title.
    """
    own = main_name(name)
    for other in (main_name(each) for each in names):
        if other in own or own in other or not (" " in other or len(other) >= LONG_WORD):
            continue
        if re.search(rf"(?<!\w){re.escape(other)}(?!\w)", line):
            return True
    return False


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
    return None if voice.misnamed(line, names) or names_another(line, notes.title_of(media), names) else line


def lines_for(rows, said=""):
    """Return his line for each of these (media, facts) titles, None for no line.

    One call to his voice for all of them. Whatever goes wrong, the answer is no lines.
    """
    try:
        text = ask(messages_for(rows, said))
        names = [notes.title_of(media) for media, _ in rows]
        allowed = voice.marks_in(said, *names, *(notes.about_title(media) for media, _ in rows), *(words for _, options in rows for words in options))
        written = lines_in(text, len(rows))
        # The first poster is the one he names: it never says he has nothing to say.
        lines = [
            None if number == 0 and isinstance(line, Honest) else settle(line, media, names, allowed)
            for number, (line, (media, _)) in enumerate(zip(written, rows, strict=True))
        ]
        logger.info("Lines for the suggestions: written %s, used %s", written, lines)
    except Exception:  # lines that can't be written leave the posters as they went out.
        logger.exception("The lines under the suggestions failed")
        return [None] * len(rows)
    return lines


def ask(messages):
    """Ask the voice for the lines; return what it wrote, or "" when it wrote none.

    Only the voice writes them: a title with no line from it keeps the true one it went
    out with, which the tool model's guesses at a maker or a scene are not worth.
    """
    started = monotonic()
    stream = model_api.stream(
        messages,
        None,
        feature="guide-poster-lines",
        model=settings.AI_VOICE_MODEL,
        client=model_api.warm_client(),
        deadline=started + CALL_TIME,
        max_tokens=TOKENS,
        reasoning=voice.EFFORT,
    )
    try:
        reply = model_api.collect(stream)
    except model_api.ModelError:
        return ""
    logger.info("The lines for the suggestions came in %.1f s", monotonic() - started)
    return "" if reply.finish == "length" else reply.text


def told(rows):
    """Return the rows with what each title's page says it is about, where none came.

    The posters are out and his own words are being written: in that time the pages of
    the titles that came with no overview are read, and a moment waited for; what they
    say of who made the title joins its facts. A title whose page isn't in time is left
    as it was.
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
        page = picks.detail(ref, until - monotonic())
        (media, options), text = rows[number], picks.synopsis_of(page)
        made = [words for words in page_facts(ref.media_type, page) if words not in options]
        if text or made:
            told_rows[number] = ({**media, **({"overview": text} if text else {})}, [*options, *made])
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
