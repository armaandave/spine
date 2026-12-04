"""The names they typed, and whether a title is one of them.

"Death weekend" is the film called exactly that, never Death Becomes Her, which has only
a word of it. A title's short form ("grand budapest"), its letters ("botw"), a slip of
the thumb ("budepest") and its name in its own language are its name all the same.
"""

import re
from dataclasses import dataclass
from difflib import get_close_matches
from itertools import groupby

from ai.guide import days, verbs
from app.providers.search_rank import normalize_search_text

# Words around a title's name that are no part of it. A name with some of these in it is
# read in pieces, and the title has each of them.
AROUND = """
i im ive we me my you your he she they us our it its this that them his her their who what how did do does
so very really pretty too quite super be been being again finally already twice alone together just also plus
with w at on in off for from by before after during without and or but then like liked love loved enjoyed hated
caught beat binged completed cleared streamed got went done good great amazing awesome incredible insane fun
best worst bad better wow omg lol ok yeah yes no not please thanks imax netflix hbo hulu disney prime dvd cinema
theater theaters trilogy saga franchise planning watchlist list lists star stars heart
"""
ASIDE = frozenset(AROUND.split()).union(verbs.SMALL, verbs.ELSE, verbs.CLAUSE, verbs.VERBS)
# Beside a name, these make it an entry of a series, which can be called anything: "the
# new jurassic park", "jurassic park part four".
NEWEST = frozenset(("new", "newest", "latest", "last", "next", "first", "second", "third"))
NUMBERED = frozenset(("one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "part", "volume", "vol", "chapter"))
# Where a title's name has a part that is a name of its own.
NAME_PARTS = re.compile(r"\s*[:(\u2013\u2014]\s*|\s-\s")
# How alike two words are when one is the other misspelled, the fewest letters of a word
# that is found run together with others ("spiderman"), and of a name's first letters.
CLOSE = 0.75
JOINED_LETTERS = 4
FIRST_LETTERS = 2


@dataclass(frozen=True)
class Name:
    """A name in their words: a stretch of them that can be a title's.

    ``lacking`` are the words of it that the title in question hasn't.
    """

    words: str
    before: str = ""
    after: str = ""
    lacking: tuple = ()

    @property
    def is_entry(self):
        """Whether it names an entry of a series by its place in it."""
        return self.before in NEWEST or self.after in NUMBERED or has_digit(self.words + self.after)

    @property
    def is_another(self):
        """Whether half of it or more isn't the title's: it is another title's name."""
        return 2 * len(self.lacking) >= len(self.words.split())


def has_digit(word):
    """Return whether there is a number in a word."""
    return any(map(str.isdigit, word))


def plain(text):
    """Return words as names are compared: no case, accents, marks or apostrophes."""
    return normalize_search_text((text or "").replace("'", "").replace(days.CURLY, ""))


def names_in(said):
    """Return the stretches of their words that can be names, in order."""
    for pattern in days.DAY_WORDS:
        said = pattern.sub(". ", said)
    found = []
    for part in days.PART_END.split(said):
        runs = [(aside, list(words)) for aside, words in groupby(plain(verbs.JOINED.sub(" and ", part)).split(), key=ASIDE.__contains__)]
        for place, (aside, words) in enumerate(runs):
            if not aside:
                before = runs[place - 1][1][-1] if place else ""
                after = runs[place + 1][1][0] if place + 1 < len(runs) else ""
                found.append(Name(" ".join(words), before, after))
    return found


def missing(name, title):
    """Return the words of a typed name that a title hasn't, whatever form they took.

    ``title`` are all the names it has. Numbers don't count: there are many ways to
    write one.
    """
    has = plain(" ".join(title)).split()
    letters, firsts = "".join(has), "".join(word[0] for word in has)
    if name.replace(" ", "") in letters:
        return ()
    return tuple(
        word
        for word in name.split()
        if not (
            has_digit(word)
            or word in has
            or (len(word) >= JOINED_LETTERS and word in letters)
            or (len(word) >= FIRST_LETTERS and word in firsts)
            or get_close_matches(word, has, n=1, cutoff=CLOSE)
        )
    )


def name_of(said, title, makers=""):
    """Return the Name they typed for a title, or None for a nickname or "it".

    That is the stretch of their words with something of the title's names in it, and
    the least that hasn't. What its makers are called doesn't count.
    """
    made_by, near = plain(makers).split(), []
    for name in names_in(said or ""):
        lacking = missing(name.words, title)
        if len(lacking) < len([word for word in name.words.split() if not has_digit(word)]):
            near.append(Name(name.words, name.before, name.after, tuple(word for word in lacking if word not in made_by)))
    return min(near, key=lambda name: len(name.lacking), default=None)


def forms(title):
    """Return a title's names as they are compared, and each whole part of one."""
    found = {plain(form).removeprefix("the ") for name in title for form in (name, *NAME_PARTS.split(name))}
    return found - {""}


def is_whole(said, title):
    """Return whether a title's name, or a whole part of it, is in their words."""
    return any(f" {form} " in f" {plain(said)} " for form in forms(title))


def is_called(words, title):
    """Return whether one of a title's names is exactly these words."""
    return words.removeprefix("the ") in {plain(name).removeprefix("the ") for name in title}


def with_typed(said, title):
    """Return a title's names, with the one they typed for it."""
    name = name_of(said, title)
    return [*title, *([name.words] if name else [])]
