"""What the app tells his voice: what it did and what is on screen, in plain words.

His voice only knows what these notes say (and what they said), so each one holds the
facts he can lean on and nothing he could get wrong, such as a date or a count from
memory.
"""

import re

from django.utils import timezone

# How many titles a note names before it says how many more there are.
NAMED = 5
# A name a provider wrapped whole in quotation marks, which he would only drop or break.
QUOTED = re.compile(r"^[\u201c\"](.+?)[\u201d\"]$")


# How a status is said about a title the person has.
STANDING = {
    "Planning": "on their planning",
    "In progress": "they're in the middle of it",
    "Completed": "they finished it",
    "Paused": "they paused it",
    "Dropped": "they dropped it",
}


def title_of(media):
    """Return a title's name as the app shows it, without quotes it is wrapped in."""
    return QUOTED.sub(r"\1", media.get("display_title") or media.get("title") or "this")


def names_on(view):
    """Return the names of the titles on screen as the app writes them."""
    if not view:
        return []
    kind = view["kind"]
    if kind == "title":
        rows = [view["title"]["media"]]
    elif kind == "titles":
        rows = [held["media"] for held in view["titles"]]
    elif kind == "suggest":
        rows = [row["media"] for row in view["suggestions"]]
    elif kind == "choice":
        rows = [row["media"] for row in view["choices"]]
    elif kind == "posts":
        rows = [post["item"]["media"] for post in view["posts"]]
    else:
        rows = []
    return [title_of(media) for media in rows]


def standing_of(media):
    """Say where the person stands on a title, from their own data, or nothing."""
    state = media.get("user_state") or {}
    return STANDING.get(state.get("status"), "they've logged it" if state.get("diary_count") else "")


def named(names):
    """Say a few names, then how many more: "heat, tenet, cure and 3 more"."""
    names = list(names)
    shown, rest = names[:NAMED], len(names) - NAMED
    text = ", ".join(shown)
    return f"{text} and {rest} more" if rest > 0 else text


def shown(view):
    """Say what the person sees under his words, from the view as sent."""
    if not view:
        return ""
    return SHOWN.get(view["kind"], lambda _: "posters with a reason under each")(view)


def shown_titles(view):
    """Say a grid of titles: its first names and how many there are in all."""
    names = [title_of(row["media"]) for row in view["titles"]]
    what = "the wall of every title" if view.get("dense") else "posters"
    return f"{what}: {named(names)} ({view['total']} in all)"


# How each kind of view is said.
SHOWN = {
    "posts": lambda _: "a card of what will be saved, waiting for them to tap the green check",
    "title": lambda view: f"the card for {title_of(view['title']['media'])}",
    "titles": shown_titles,
    "list": lambda view: f"their list {view['list'].get('name')}",
    "choice": lambda _: "the titles to tap",
}


# Told to his voice with every note: how to stay true about a title.
GUARD = (
    "if a title came out in the last year, or you don't know it well, say only what this note"
    " and its overview say. don't give away anything past what they've finished."
)
# Where a note is about one title, he is told which kind it is: one from before this
# year he knows and may say a true thing about, a newer one only as the note says.
SPOILERS = "don't give away anything past what they've finished."
# About their own data on a title, he says only what the note does.
ONLY_THE_NOTE = f"say only what this note and its overview say. {SPOILERS}"
# Said before words the tool model wrote, so his voice says them its own way.
ROUGH = "rough notes from the app, not your words and not your voice, say it as yourself:"
# How many characters of a title's overview the voice reads.
OVERVIEW = 200


def overview_of(media):
    """Return the start of a title's overview, to the end of a sentence if it fits."""
    text = " ".join((media.get("overview") or "").split())
    if len(text) <= OVERVIEW:
        return text
    cut = text[:OVERVIEW]
    stop = max(cut.rfind(". "), cut.rfind("! "), cut.rfind("? "))
    return cut[: stop + 1] if stop > OVERVIEW // 2 else cut.rstrip(" ,;") + "..."


def about_title(media, *, told=True):
    """Say a title: name, year, what the person did with it, and what it is about.

    ``told`` is whether to say what it is about: a note about many titles says it of
    the one he names only.
    """
    year = media.get("year") or str(media.get("release_date") or "")[:4]
    standing = standing_of(media)
    parts = [f"{title_of(media)}{f' ({year})' if year else ''}"]
    if standing:
        parts.append(standing)
    overview = overview_of(media) if told else ""
    return ", ".join(parts) + (f". overview: {overview}" if overview else "")


def knows(media, today=None):
    """Return whether he knows this title well: it came out before this year."""
    year = media.get("year") or str(media.get("release_date") or "")[:4]
    try:
        return int(year) < (today or timezone.localdate()).year
    except (TypeError, ValueError):
        return False


def guard_for(media, today=None):
    """Say how he may talk about one title: from what he knows of it, or by the note."""
    name = title_of(media)
    if knows(media, today):
        return f"you know {name} well: you can say what you really remember of it, only what you're sure of. {SPOILERS}"
    return f"{name} is too new for you to know well: say only what this note and its overview say. {SPOILERS}"


def with_facts(note, facts, *, say_one=False, guard=GUARD):
    """Add what the voice may pick from, and the guard, to a note.

    With ``say_one`` (a count) one of the facts goes with the number: a number alone
    says little, and praise for it says nothing.
    """
    if facts and say_one:
        picks = f" put one of these true things next to the number, in your own words: {' '.join(facts)}"
    else:
        picks = f" things you can say, pick one at most and only if it fits: {' '.join(facts)}" if facts else ""
    return f"{note}{picks} {guard}"


def count_line(count, heading):
    """Return a line that says a count, from the data: "150 films in 2026"."""
    words = (heading or "").strip().lower()
    return f"{count} {words}".strip() if words else str(count)


def talk_note(draft, glance, *, trouble=False):
    """Return the note for small talk: no read answers it, so he answers as himself.

    ``draft`` is what the tool model wrote, rough notes in no voice of his, ``glance``
    the true things he knows of their diary and the hour, and ``trouble`` is set when
    their words may be of someone in real distress: then there is no act.
    """
    note = "they're just talking to you: answer as yourself, to what they said."
    if trouble:
        note += " they may be in real trouble. drop the act: plain, warm, a few words, no jokes, nothing about their diary."
        return f"{note} say you're glad they said it, and that someone who can really help is worth reaching tonight: a friend, family, or a crisis line where they live."
    if draft:
        # Words the tool model wrote can claim a change nobody made.
        note += f" nothing was saved or changed. {ROUGH} {draft}"
    if glance:
        note += f" true things you know, most lines need none: use at most one, only when it makes the line better, never make one up: {' '.join(glance)}"
    return note


def opinion_note(view):
    """Return the note for his take on a title: what he thinks, never their numbers.

    His take comes from him. Their data would only tempt him to say how often they
    watched it or what they gave it, which the card already shows.
    """
    media = view["title"]["media"]
    return (
        f"they asked what he thinks of {about_title(media)}. say your own take on the title itself: "
        "one specific true thing you would say about it as a friend with opinions, like a scene, the music, "
        "a performance or what it does to you. never about their numbers, their stars or how often they watched it. "
        f"showing the card for {title_of(media)}. nothing was saved or changed: don't say anything was. {guard_for(media)}"
    )


def answer_note(finish, facts=(), *, trouble=False):
    """Return the note for an answer: the facts, and what is on screen next to them."""
    if finish.talk and not finish.view:
        return talk_note(finish.facts.strip(), facts, trouble=trouble)
    words = finish.facts.strip()
    view = finish.view
    if finish.opinion and view and view["kind"] == "title":
        return opinion_note(view)
    on_screen = shown(view)
    if finish.kind == "nothing":
        words = f"{ROUGH} {words}"
    note = f"{words} showing {on_screen}." if on_screen else words
    if finish.kind == "nothing":
        note += " nothing was saved or changed: don't say anything was."
    if view and view["kind"] == "title":
        note += f" the title: {about_title(view['title']['media'])}."
    wall = bool(view) and view["kind"] == "titles" and bool(view.get("dense"))
    if wall:
        note += f" say the count, {view['total']}, in your line."
    # A card answers a question about their own data: no conditions for him to weigh.
    guard = ONLY_THE_NOTE if view and view["kind"] == "title" else GUARD
    return with_facts(note, facts, say_one=wall, guard=guard)


def suggest_note(finish, facts=()):
    """Return the note for suggestions: each title with its reason, and the one to name.

    The first is the best for tonight and never an older one from their planning, so
    it is the one his line names: left to choose, he reached for the older one.
    """
    rows = finish.view["suggestions"]
    picks = [f"{about_title(row['media'], told=not number)}.{f' why: {row['why']}' if row['why'] else ''}" for number, row in enumerate(rows)]
    asked = finish.facts.strip() or "they want something to start."
    first = title_of(rows[0]["media"])
    note = (
        f"{asked} showing these as posters to tap, best first: {' | '.join(picks)}. "
        f"name {first}, the first one, as the one for tonight and say why it is special. name no other."
    )
    if finish.repeats:
        # Never a word of the pool running out: he just suggests, calling none new.
        note += " never call any of these new."
    if finish.feeling:
        note += (
            f" they told him how they feel and want {finish.feeling}: start with a few warm words for that, "
            f"as a friend would, then {first}."
        )
    return with_facts(note, facts, guard=guard_for(rows[0]["media"]))


def choice_note(finish):
    """Return the note for a question: nothing is saved yet, and what to pick from."""
    view = finish.view
    if view is not None and view["kind"] == "choice":
        options = []
        for row in view["choices"]:
            standing = standing_of(row["media"])
            options.append(f"{title_of(row['media'])} ({row['label']}{', ' + standing if standing else ''})")
        unfound = f'nothing is called "{finish.unfound}" here, so say that, and that these are the nearest. ' if finish.unfound else ""
        return with_facts(f"{unfound}not saved yet, need to know which: {', '.join(options)}. showing all of them, and they tap the one they mean.", ())
    options = [reply["text"] for reply in finish.replies]
    held = f" showing {shown(view)}." if view else ""
    return with_facts(f"not saved yet. {finish.facts.strip()} the choices, as words they can tap: {', '.join(options)}.{held}", ())


# The check settled it, so his reaction opens nothing again.
SETTLED = "they saw the card and said yes to it, so nothing is open: never ask which one it is, which day, or whether to save it."
# The card shows the save, so his line is about the title or what they said: never the
# saving ("done", "got it") and never the title's name alone.
NOT_THE_SAVE = "the card shows that already: say what you feel about the title or what they said, never that it saved, never only its name."
# The same for a change that was taken back: told it was saved, he said it stays.
TAKEN_BACK = "they wanted that change gone, and it is: all stands as it did before it. react to that, never as if it is saved or stays, never only a title's name."


def saved_note(outcomes, subjects, about=()):
    """Return the note for the reaction after a save: what was saved, and more.

    What was taken back comes first, as undone, and with nothing else nothing was saved.
    ``about`` says which titles those are and where they are in them now, and
    ``subjects`` are plain facts he can pick from (a rewatch, who it beats on a top
    list), worked out from the person's own data.
    """
    undone = [outcome.result["done"] for outcome in outcomes if outcome.tool == "undo"]
    kept = [outcome.summary.rstrip(".") + "." for outcome in outcomes if outcome.summary]
    saved = ["saved.", *kept] if len(undone) < len(outcomes) else []
    return with_facts(" ".join([*undone, *saved, *about[:NAMED], SETTLED, NOT_THE_SAVE if saved else TAKEN_BACK]), subjects)
