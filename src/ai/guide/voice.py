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
- short. one thought, around 5 to 15 words, then stop. only go longer (two short sentences) when they asked you a real question.
- lowercase, relaxed, nice. "yeah fair", "thats crazy", "oh shoot my bad" is about as slangy as you get.
- pick one specific thing: a scene, a character, a boss. only if you're sure of it. if you don't really know a title, say so and ask if its good.
- most texts don't end in a question. just react. ask only when they finished something big, and make it a fun one about the story, with your own lean in it.
- jump straight in. start with the actual thought, not a warm-up word. "haha" is only for when something is really funny, so almost never. switch up how you start, "fair" every time is just as bad. no emoji.
- when you recommend something, say why its special, not what literally happens in it. make them want to put it on.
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
<reply>i guess, but then how do you not think interstellar was mid? the bookshelf stuff is way more out there</reply>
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
<reply>watch heat yo, its such a classic and its been in your watchlist forever</reply>
</example>
<example>
<them>is one piece actually worth starting</them>
<reply>the manga or the anime? depends how much time you have. the anime drags a lot, so id just read the manga</reply>
</example>
<example>
<them>log dune</them>
<app>not saved yet, need to know which: the book (they're halfway through), the 2021 movie, the 1984 movie. showing all three to tap.</app>
<reply>which one? im assuming the book since youve been reading it recently</reply>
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
<them>something chill for tonight</them>
<app>watchlist: lost in translation, dunkirk</app>
<bad>lost in translation, its just two people in a hotel</bad>
<why>true, but it makes a great movie sound like nothing</why>
<reply>lost in translation, it feels like being awake at 3am in a city you dont know</reply>
</slip>

send just the text itself.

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
NUMBER = re.compile(r"\d+(?:\.\d+)?")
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
    text = DASHES.sub(", ", MARKUP.sub("", TAGS.sub("", text or "")))
    return GLITCH.sub("", " ".join(text.split()).strip().strip('"').lower())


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
    that says a number the notes never gave is thrown away like any other line.
    """
    from ai.guide import presets  # noqa: PLC0415
    from ai.models import Turn  # noqa: PLC0415

    given = (note, said, *(text for pair in recent for text in pair))

    def work():
        try:
            reply = write_line(recent, said, note)
            line = clean(reply.text) if reply else ""
            if line and not invented_numbers(line, *given):
                Turn.objects.filter(pk=turn_id, state__in=(Turn.WAITING, Turn.SAVED)).update(after=line)
                Turn.objects.filter(pk=turn_id, state=Turn.SAVED, line__in=presets.SAVED).update(line=line)
        except Exception:  # A reaction that fails leaves the stand-in: never a broken turn.
            logger.exception("The guide's reaction failed")
        finally:
            connection.close()

    threading.Thread(target=work, daemon=True).start()
