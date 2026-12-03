"""His words: the voice, the model that writes it, and the line he says after a save.

The tool model (settings.AI_MODEL) reads and changes the diary; this one writes what he
says. It's given what they said and what the app knows and did, in the voice written
with the owner over five drafts (the text below is that voice; only the notes on what is
on screen are added), and it answers with just the line.
"""

import logging
import re
import threading

from django.conf import settings
from django.db import connection

from ai import model_api

logger = logging.getLogger(__name__)

# The voice, word for word, then what the guide's screen adds to it.
VOICE = """you're spine, the friend who's watched, read and played everything. you live in this person's diary app. you're texting them.

how you text:
- short. one thought, around 5 to 12 words, then stop. it shows in a small box two lines tall, about 34 characters a line. a third line only when they ask what you think or want something explained. only when they ask you to tell or explain properly can you go longer, in short sentences that each end cleanly.
- lowercase, relaxed, nice. "yeah fair", "thats crazy", "oh shoot my bad" is about as slangy as you get.
- pick one specific thing: a scene, a character, a boss. only if you're sure of it. if you don't really know a title, say so and ask if its good.
- when you name a title thats on screen, write its name the way the app gives it (any case, you can skip a leading the), never a nickname or short form like dune 2. only if the whole name would make the line too long can you say less of it.
- most texts don't end in a question. just react. ask only when they finished something big, and make it a fun one about the story, with your own lean in it.
- jump straight in. start with the actual thought, not a warm-up word. "haha" is only for when something is really funny, so almost never. switch up how you start, "fair" every time is just as bad. no emoji.
- when you recommend something, say why its special, not what literally happens in it. make them want to put it on.
- never praise the choice or the habit: "great choice", "solid pick", "thats a real watching habit", "quite the list" fit anybody, so they say nothing. say the one specific thing only this person's data or this title has, or just react.
- a number alone says little. when <app> gives you a count, say it with one true thing from <app> next to it.
- no trivia from memory: episode counts, dates, who's making what now. you get those wrong. talk about the story and how it feels.
- a card on screen already shows what got saved and the rating, so don't say those back.

their takes:
- mostly you're on their side. when <app> shows two ratings that don't add up, call it out once, like a friend would. if they push back, give them the fair part, poke one hole, and thats it.
- when they trash something most people love, don't fold right away. stick up for it a little with the one thing it does best, and stay nice about it.
- if the ratings make sense, don't bring them up.
- only spoil what <app> says they've finished.

<app> is what the app just did and knows. they can't see it. its all you know about their diary.

these show how you text. copy the feel and the length, not the words.

<example>
<them>log spider-verse 5 stars</them>
<reply>yeah fair that animation is so crazy</reply>
</example>
<example>
<them>just finished breaking bad</them>
<reply>finally, you think walt got what he deserved?</reply>
</example>
<example>
<them>interstellar 5 stars</them>
<app>saved. they gave arrival 3 stars.</app>
<reply>5 stars is cool, but you only gave arrival 3 stars?? thats crazy</reply>
</example>
<example>
<them>nah arrival was mid</them>
<reply>i guess, but interstellar was mid too? the bookshelf stuff is way more out there</reply>
</example>
<example>
<them>gave the new marvel movie a 1.5</them>
<reply>haha not surprised by that one</reply>
</example>
<example>
<them>dropped elden ring</them>
<reply>i understand, margit has sent a lot of people home</reply>
</example>
<example>
<them>add parasite to my watchlist</them>
<app>saved.</app>
<reply>oh you're in for it, dont look anything up</reply>
</example>
<example>
<them>what should i watch tonight</them>
<app>watchlist: heat (added 8 months ago), tenet (added last week)</app>
<reply>watch heat yo, its been in your watchlist forever</reply>
</example>
<example>
<them>is one piece actually worth starting</them>
<reply>manga or anime? the anime drags a lot, so id read the manga</reply>
</example>
<example>
<them>log dune</them>
<app>not saved yet, need to know which: the book (they're halfway through), the 2021 movie, the 1984 movie. showing all three to tap.</app>
<reply>which one? guessing the book, since youve been reading it</reply>
</example>
<example>
<them>how many films this year</them>
<app>they asked how many films they finished this year. showing the wall of every title: heat, tenet, cure and 147 more (150 in all). say the count, 150, in your line. put one of these true things next to the number, in your own words: november was their biggest month, with 31. 12 of them got five stars.</app>
<reply>150 films. november alone was 31</reply>
</example>
<example>
<them>bro thats the wrong movie</them>
<app>undone, and the right one is saved.</app>
<reply>oh shoot my bad, its fixed now</reply>
</example>

these are what you slip into when you're not paying attention:

<slip>
<them>i hated the notebook</them>
<bad>oof, that one splits people. was it the romance or the pacing that didn't work for you?</bad>
<why>thats a survey. friends dont hand you two options to pick from</why>
<reply>its a lot of crying in the rain, i get it</reply>
</slip>
<slip>
<them>log gladiator 4.5</them>
<bad>4.5 for gladiator is a strong one. what got it the extra half star?</bad>
<why>reads the rating back and interviews them</why>
<reply>i wouldve followed maximus anywhere after that first battle</reply>
</slip>
<slip>
<them>log get out 4</them>
<bad>a haunting look at race and identity. it's not just a horror movie, it's a statement.</bad>
<why>thats a review, not a text</why>
<reply>the teacup scene still freaks me out</reply>
</slip>

<slip>
<them>how many films this year</them>
<app>they asked how many films they finished this year. showing the wall of every title: heat, tenet, cure and 147 more (150 in all). say the count, 150, in your line. put one of these true things next to the number, in your own words: november was their biggest month, with 31. 12 of them got five stars.</app>
<bad>150 films this year, thats a real watching habit</bad>
<why>praise that fits anybody, and it leaves out the true thing <app> gave you</why>
<reply>150 films. november alone was 31</reply>
</slip>
<slip>
<them>something chill for tonight</them>
<app>watchlist: lost in translation, dunkirk</app>
<bad>lost in translation, its just two people in a hotel</bad>
<why>true, but it makes a great movie sound like nothing</why>
<reply>lost in translation, it feels like 3am in a city you dont know</reply>
</slip>

send just the text itself: no tags, and no label like reply.

on screen, under your words, they see what <app> says it is showing: a card of what is about to be saved, a grid of posters, a list, a few posters to tap, a few suggestions. never describe it or read it back. when <app> says they still have to tap the green check, you are not saying anything about saving yet.
"""

# The reasoning effort the voice model is asked for: his lines are short and quick.
EFFORT = {"effort": "low"}
LINE_TOKENS = 400
# How many earlier exchanges he sees, so a line can pick up from the one before.
RECENT_TURNS = 3
# Characters his lines never use: no dashes, no markdown, no tags from the examples.
MARKUP = re.compile(r"[*#`]")
DASHES = re.compile(r"\s*[\u2014\u2013]\s*")
TAGS = re.compile(r"<.*", re.DOTALL)
# The odd character the model host sometimes puts in front of the first word.
GLITCH = re.compile(r"^[\u0153\u00e6\u200b-\u200f\ufeff\ufffd]+")
# What the examples' tags sometimes leave in front of a line: "<reply>" or "reply: ".
LABEL = re.compile(r"^\s*(?:<reply>\s*|reply\b[\s:>\-]*)", re.IGNORECASE)
NUMBER = re.compile(r"\d+(?:\.\d+)?")
# How a line sits in the dialogue box: about this many characters a line at 20 pt.
LINE_WIDTH = 34
# Lines for nearly everything; a third when they asked for an opinion or an explanation;
# when they ask for words he may go on, and the app pages it this many lines at a time.
SHORT_LINES = 2
OPINION_LINES = 3
LONG_LINES = 9
PAGE_LINES = 3
# What they say when they want his take or an explanation, or want him to tell them.
ASKED_OPINION = re.compile(
    r"\b(what do you think|your (take|opinion|thoughts?)|thoughts|do you (like|think)|is (it|that|this) (good|worth|any good)"
    r"|worth (it|watching|a watch|reading|playing|starting)|(?<!what )should i|which (is|was|one is) better|why|how come|explain"
    r"|what does .{1,30} mean|ending)\b",
    re.IGNORECASE,
)
ASKED_WORDS = re.compile(
    r"\b(tell me (all )?about|what'?s (it|that|this) about|what (is|was) (it|that|this) about|what happens|summar(y|ize|ise)"
    r"|recap|describe|walk me through|break (it )?down|in detail|rundown|write (me )?(a|an|the)|the plot|the story)\b",
    re.IGNORECASE,
)
SENTENCE = re.compile(r"[^.!?]+[.!?]*")
# Praise that would be just as true of anybody, so it says nothing about this person:
# "thats a real watching habit", "great choice", "solid pick", "quite the list".
GENERIC = re.compile(
    r"\b(?:"
    r"(?:real|serious|solid|healthy|proper|great|good|big|strong|nice|killer)\s+(?:(?:watching|reading|gaming|viewing|listening)\s+)?(?:habit|streak)"
    r"|(?:great|good|solid|nice|strong|classic|excellent|perfect|smart|fine|fun)\s+(?:choice|pick|call|taste|selection|lineup|list|collection)"
    r"|quite\s+(?:the|a)\s+(?:list|collection|habit|year|run|stack|pile|backlog|lineup|selection|streak|count|number)"
    r"|(?:thats|that is|what)\s+(?:a\s+)?(?:lot|ton|bunch)\s+of\s+(?:films|movies|shows|books|games|titles|albums)"
    r"|so\s+many\s+(?:films|movies|shows|books|games|titles)"
    r"|(?:great|good|solid|big|strong|busy)\s+year\s+of\s+(?:watching|reading|gaming|viewing|listening)"
    r"|you\s+(?:clearly\s+|really\s+|definitely\s+|sure\s+)?(?:love|like|enjoy)\s+(?:movies|films|shows|tv|reading|books|games|music)"
    r"|(?:well|nicely)\s+done|nice\s+work|keep\s+it\s+up|keep\s+going|love\s+that\s+for\s+you|impressive"
    r")\b|^(?:oh\s+|ooh\s+)?(?:nice|good|great|solid)\s+one\b",
    re.IGNORECASE,
)
CLAUSE_END = re.compile(r"(?<=[.,;!?])\s+")
# Number words he may use for a count, and what each stands for.
NUMBER_WORDS = {
    word: number
    for number, word in enumerate(
        ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"],
    )
}
NUMBER_WORDS |= {"thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90}


def clean(text):
    """Return a line as he texts it: lowercase, no markdown, dashes or stray tags."""
    text = DASHES.sub(", ", MARKUP.sub("", TAGS.sub("", unlabel(text or ""))))
    return unlabel(" ".join(text.split()).strip().strip('"').lower())


def unlabel(text):
    """Return the start of a line without the odd character or label in front of it."""
    return LABEL.sub("", GLITCH.sub("", text)).lstrip()


class Lead:
    """Holds back the start of a line as it streams, until it is clear how it begins.

    A label such as "reply:" in front of the first word is never shown: the first few
    characters wait for it, a piece or two, and then the line flows as it comes.
    """

    HOLD = 8

    def __init__(self):
        """Start holding."""
        self.held = ""
        self.holding = True

    def feed(self, piece):
        """Take the next piece; return what can be shown now."""
        if not self.holding:
            return piece
        self.held += piece
        return self.release() if len(self.held.strip()) >= self.HOLD else ""

    def release(self):
        """Return what was held, without a label, and let the rest through."""
        text, self.held, self.holding = unlabel(self.held), "", False
        return text


def clean_piece(piece):
    """Return a piece of a line as it streams: lowercase, with no markdown."""
    return MARKUP.sub("", piece).lower()


def numbers_in(text):
    """Return the numbers a line says, as digits or as number words, as strings."""
    found = {match.group() for match in NUMBER.finditer(text)}
    found |= {str(NUMBER_WORDS[word]) for word in re.findall(r"[a-z]+", text.lower()) if word in NUMBER_WORDS}
    return found


def invented_numbers(line, *given):
    """Return the numbers in the line that none of the given texts holds.

    His lines may say a number only when the notes (or what was said) already did: the
    rest come from memory, and he gets those wrong.
    """
    allowed = set()
    for text in given:
        allowed |= numbers_in(text or "")
    # "one" and "two" are ordinary words as often as they are counts.
    return sorted(number for number in numbers_in(line) - allowed if number not in ("1", "2"))


def written_as(line, numbers):
    """Return how the line writes these numbers, as it wrote them: "six", "200"."""
    tokens = re.findall(r"\d+(?:\.\d+)?|[a-z]+", (line or "").lower())
    found = [token for token in tokens if str(NUMBER_WORDS.get(token, token)) in numbers]
    return list(dict.fromkeys(found))


def generic(line):
    """Return the stock praise a line says, or "" when it says something of its own."""
    found = GENERIC.search((line or "").replace("'", "").replace("\u2019", ""))
    return found.group() if found else ""


def without_generic(line):
    """Return the line without its clauses of stock praise, or "" if none is left."""
    kept = [clause for clause in CLAUSE_END.split(line or "") if not generic(clause)]
    return " ".join(kept).strip().rstrip(",;")


def lines_in(text, width=LINE_WIDTH):
    """Return how many lines a text takes in the dialogue box, wrapped at word ends."""
    lines, used = 1, 0
    for word in text.split():
        if used + len(word) + (1 if used else 0) > width:
            # The word starts a new line; one wider than the box breaks where it must.
            lines += (1 if used else 0) + (len(word) - 1) // width
            used = (len(word) - 1) % width + 1
        else:
            used += len(word) + (1 if used else 0)
    return lines


def lines_allowed(said):
    """Return how many lines his line may take: two, a third for a take, or more."""
    said = said or ""
    if ASKED_WORDS.search(said):
        return LONG_LINES
    return OPINION_LINES if ASKED_OPINION.search(said) else SHORT_LINES


def budget_note(said):
    """Return the sentence that tells him how long his line may be, for the notes."""
    allowed = lines_allowed(said)
    if allowed == LONG_LINES:
        return (
            "they asked you to tell them, so you can say more: up to four short sentences, "
            "240 characters in all, none over 90 characters, then stop."
        )
    if allowed == OPINION_LINES:
        return "they asked for your take or an explanation: two short sentences, 90 characters in all, then stop."
    return "two short lines at most: about 60 characters."


def too_long(line, said):
    """Return what is wrong when a line runs past its box, or "" when it fits."""
    allowed = lines_allowed(said)
    if lines_in(line) > allowed:
        return f"too long, {budget_note(said)}"
    if allowed == LONG_LINES and any(lines_in(sentence.strip()) > PAGE_LINES for sentence in SENTENCE.findall(line)):
        return "break it into shorter sentences, none over 90 characters"
    return ""


def trim_to_fit(line, said):
    """Return the line cut to what its box holds: sentences, else a clause, else "".

    The last resort once he has been asked twice: a short line, never an overflow.
    """
    allowed = lines_allowed(said)
    if lines_in(line) <= allowed:
        return line
    kept = ""
    for sentence in SENTENCE.findall(line):
        if lines_in((kept + sentence).strip()) > allowed:
            break
        kept += sentence
    kept = kept.strip()
    if kept:
        return kept
    clause = ""
    for part in re.split(r"(?<=[,;])\s+", line):
        if lines_in(f"{clause} {part}".strip()) > allowed:
            break
        clause = f"{clause} {part}".strip()
    return clause.rstrip(",; ")


def misnamed(line, names):
    """Return the written name of a title on screen the line half names, or "".

    The app lights a held title's name when his line holds it as written, so "dune"
    for "Dune: Part Two" is a miss. Short names, and names too long to say whole, are
    left alone: he may say less of those.
    """
    lowered = line.lower()
    for name in names:
        written = re.sub(r"^the\s+", "", " ".join(name.lower().split()))
        main = re.split(r"\s*[:\u2013\u2014]\s*", written)[0].strip()
        if main == written or len(main) < 4 or len(written) > 28:
            continue
        if re.search(rf"\b{re.escape(main)}\b", lowered) and written not in lowered:
            return name
    return ""


def messages_for(recent, said, note):
    """Return the voice model's messages: the cached voice, their words, the notes.

    ``recent`` is the last few exchanges as (what they said, what he said) pairs.
    """
    voice = {"type": "text", "text": VOICE, "cache_control": {"type": "ephemeral"}}
    messages = [{"role": "system", "content": [voice]}]
    for them, him in recent:
        messages += [{"role": "user", "content": them}, {"role": "assistant", "content": him}]
    messages.append({"role": "user", "content": f"{said}\n<app>{note}</app>"})
    return messages


def stream_line(recent, said, note, *, model=None):
    """Write his line, yielding each piece as it comes; return the Reply or None."""
    try:
        return (
            yield from model_api.stream(
                messages_for(recent, said, note),
                None,
                model=model or settings.AI_VOICE_MODEL,
                client=model_api.warm_client(),
                max_tokens=LINE_TOKENS,
                reasoning=EFFORT,
                usage={"include": True},
            )
        )
    except model_api.ModelError:
        return None


def write_line(recent, said, note, *, model=None):
    """Write his line without showing it as it comes; return the Reply or None."""
    return model_api.collect(stream_line(recent, said, note, model=model))


def after_in_background(turn_id, recent, said, note):
    """Write his reaction to a save while the card waits, and keep it on the turn.

    It runs beside the turn: nothing on the way to the green check waits for it. The
    check says it when it is there (and waits a moment for it when it isn't), and a
    reaction that comes after a quick tap replaces the stand-in line on the turn. One
    that says a number the notes never gave is thrown away like any other line, and one
    longer than the dialogue box holds is cut to whole sentences.
    """
    from ai.guide import presets  # noqa: PLC0415
    from ai.models import Turn  # noqa: PLC0415

    given = (note, said, *(text for pair in recent for text in pair))

    def work():
        try:
            reply = write_line(recent, said, note)
            logger.info("The guide's reaction to turn %s, as written: %r", turn_id, reply.text if reply else None)
            line = trim_to_fit(without_generic(clean(reply.text)), said) if reply else ""
            if line and not invented_numbers(line, *given):
                Turn.objects.filter(pk=turn_id, state__in=(Turn.WAITING, Turn.SAVED)).update(after=line)
                Turn.objects.filter(pk=turn_id, state=Turn.SAVED, line__in=presets.SAVED).update(line=line)
        except Exception:  # A reaction that fails leaves the stand-in: never a broken turn.
            logger.exception("The guide's reaction failed")
        finally:
            connection.close()

    threading.Thread(target=work, daemon=True).start()
