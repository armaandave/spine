"""His line under each suggestion: one call for all of them, sent after the posters.

The posters go out at once, with no line under them. At the same moment one call to his
voice starts, for every title of the set, and while his own words are written beside it.
When both are done a second view goes out, the same posters with his line for each: one
thing he'd say holding that title out, about eight words, true, with no number in it.
A title he has nothing true to say of gets none (null). A call that fails, or doesn't
come in time, leaves the posters as they went out: the turn never waits long for it.
"""

import json
import logging
import re
from time import monotonic
from types import SimpleNamespace

from django.conf import settings

from ai import model_api
from ai.guide import notes, picks, steer, voice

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
    "what it does to you. put the title's name in when it fits, or a character's. true things only: what its notes "
    "say, or what you're really sure of about a title you know well. never a scene, what happens in it or where "
    "anyone ends up (they spoil, and you misremember them), never a word that fits "
    "anything ('loud', 'serious', 'tense', 'a great pick'), never what kind of title it is, never the overview said "
    "back, no numbers, and nothing about what they did with it or how long it has waited. a title too "
    "new for you gets one thing out of its overview, a character or the place. the first title is the one he "
    "names out loud, so it gets a line whenever its overview or what you know gives you one true thing, and "
    "one thing its overview says is enough. when you aren't sure of one true thing about a title, null: a "
    "guess is worse than nothing. these show the feel and the length, not the "
    "words: 'the sisters in arcane carry the whole thing', "
    "'hades makes dying feel like progress'. write the apostrophes in contractions (it's, don't). answer with json "
    'only, one entry for each title in this order: {"lines": ["...", null, "..."]}'
)
# What each title is told with: whether he knows it, which decides what he may say.
KNOWS = "you may know it: say what you're sure of, or what its overview says"
TOO_NEW = "too new for you to know: only what its overview says"
NOTHING = ("null", "none", "n/a", "")
JSON = re.compile(r"\{.*\}", re.DOTALL)


def bare(view):
    """Return the view as the posters first go out: with no line under any of them."""
    return {**view, "suggestions": [{**row, "why": None} for row in view["suggestions"]]}


def messages_for(rows, said):
    """Return the voice's messages for the lines: what they said, then the titles."""
    titles = []
    for number, (media, raw) in enumerate(rows, 1):
        knows = KNOWS if notes.knows(media) else TOO_NEW
        found = f" app note, mostly not worth saying: {raw}." if raw else ""
        titles.append(f"{number}. {notes.about_title(media)}. {knows}.{found}")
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
    isn't mended or cut: that poster has no line.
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
    """Return his line for each of these (media, raw note) titles, None for no line.

    One call to his voice for all of them. Whatever goes wrong, the answer is no lines.
    """
    try:
        text = ask(messages_for(rows, said))
        names = [notes.title_of(media) for media, _ in rows]
        allowed = voice.marks_in(said, *names, *(notes.about_title(media) for media, _ in rows))
        written = lines_in(text, len(rows))
        lines = [settle(line, media, names, allowed) for line, (media, _) in zip(written, rows, strict=True)]
    except Exception:  # lines that can't be written leave the posters bare.
        logger.exception("The lines under the suggestions failed")
        return [None] * len(rows)
    # Two titles with one line between them have said nothing about either.
    return [line if line is None or lines.count(line) == 1 else None for line in lines]


def ask(messages):
    """Ask the voice for the lines; return what it wrote, or "" when it wrote none."""
    stream = model_api.stream(
        messages,
        None,
        model=settings.AI_VOICE_MODEL,
        client=model_api.warm_client(),
        deadline=monotonic() + CALL_TIME,
        max_tokens=TOKENS,
        reasoning=voice.EFFORT,
        usage={"include": True},
    )
    try:
        reply = model_api.collect(stream)
    except model_api.ModelError:
        return ""
    return "" if reply.finish == "length" else reply.text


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


def begin(view, said=""):
    """Start writing his lines for a suggestion's titles, beside his own line."""
    rows = [(row["media"], row.get("why") or "") for row in view["suggestions"]]
    return steer.POOL.submit(lines_after_pages, rows, said)


def end(later, view):
    """Return the view with his lines in it, waiting a moment more if need be."""
    try:
        lines = later.result(timeout=JOIN_WAIT)
    except TimeoutError:  # lines that aren't there in time leave the posters bare.
        lines = []
    lines = lines or [None] * len(view["suggestions"])
    return {**view, "suggestions": [{**row, "why": line} for row, line in zip(view["suggestions"], lines, strict=True)]}


def written(view):
    """Return whether any title of this view of suggestions has a line under it."""
    return any(row.get("why") for row in view["suggestions"])
