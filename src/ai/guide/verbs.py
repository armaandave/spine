"""The kinds of title their verb can be about: nobody watches a game.

"Watched death last weekend" names a film, a show or an anime, whatever else with that
word in its name they're in the middle of. A verb counts for the title it is about, the
one named right after it: "watched heat, add hades to my planning" says nothing of the
second.
"""

import re
from dataclasses import dataclass
from difflib import SequenceMatcher

from ai.guide import fame
from app.providers.search_rank import normalize_search_text

# The kinds each thing a person does with a title stands for.
TO_KINDS = {
    "watch": ("movie", "tv", "anime"),
    "read": ("book", "manga", "comic"),
    "play": ("game",),
    "listen": ("music",),
}
VERBS = {
    **dict.fromkeys(("watch", "watched", "watching", "rewatched", "rewatching", "saw", "seen"), TO_KINDS["watch"]),
    **dict.fromkeys(("read", "reading", "reread", "rereading"), TO_KINDS["read"]),
    **dict.fromkeys(("play", "played", "playing", "replayed", "replaying"), TO_KINDS["play"]),
    "heard": TO_KINDS["listen"],
    # People listen to books too.
    **dict.fromkeys(("listen", "listened", "listening"), (*TO_KINDS["listen"], "book")),
}
# Before one of those words, these make it a thing: "saw the play hamilton".
ARTICLES = frozenset(("a", "the", "my", "this", "that"))
KINDS = {kind: frozenset((*names, *(f"{name}s" for name in names))) for kind, names in fame.KIND_WORDS.items()}
# What can stand between a verb and the name: "the first two episodes of", "a lot of".
SMALL = frozenset((
    "a", "an", "the", "all", "both", "some", "any", "more", "another", "each", "every", "my", "to", "of",
    "through", "just", "up", "first", "second", "third", "last", "latest", "next", "new", "old", "half",
    "rest", "most", "bit", "lot", "few", "couple", "one", "two", "three", "four", "five", "six", "seven",
    "eight", "nine", "ten", "episode", "episodes", "ep", "eps", "season", "seasons", "chapter", "chapters",
    "ch", "issue", "issues", "volume", "volumes", "vol", "part", "parts", "page", "pages", "minute",
    "minutes", "hour", "hours",
)).union(*KINDS.values())
# Between two names of one verb: "watched heat and sinners".
JOINS = frozenset(("and", "or", "then"))
# What starts something else, so a verb before it is about another title.
ELSE = frozenset((
    "add", "put", "log", "logged", "rate", "rated", "give", "gave", "drop", "dropped", "pause", "paused",
    "plan", "start", "started", "finish", "finished", "remove", "take", "move", "make", "want", "need",
    "mark", "about", "for", "that", "than", "while", "because", "since", "but", "is", "was",
))
# A name these follow isn't what the verb is about: "saw dune is on netflix".
CLAUSE = frozenset((
    "is", "are", "was", "were", "has", "had", "got", "gets", "looks", "sounds", "might", "will", "comes",
    "came", "s",
))
# They only came across it and want it: "saw silksong on sale, put it on my planning".
NOTICED = frozenset(("saw", "read", "heard"))
WANTED = frozenset(("planning", "watchlist", "wishlist", "backlog"))
SENTENCE_END = re.compile(r"[.;!?\n]+(?:\s+|$)")
JOINED = re.compile(r",(?=\s)|\s[&+]\s")


def kinds_said(said, kinds):
    """Return the kinds among these that their words name ("a short book"), or all.

    For a suggestion: "a short book for the plane" is to read, and no manga.
    """
    used = set(normalize_search_text(said).split())
    return [kind for kind in kinds if KINDS[kind] & used] or list(kinds)


@dataclass(frozen=True)
class Limit:
    """The kinds a title can be, and the verb of theirs that says so."""

    verb: str
    kinds: tuple

    @property
    def words(self):
        """Return the kinds as the tools call them: "movie, tv or anime"."""
        return " or ".join(filter(None, (", ".join(self.kinds[:-1]), self.kinds[-1])))

    def searched(self):
        """Say to the model what a search was held to."""
        return f'They said "{self.verb}", so only {self.words} was searched. When none of these is the one, say you can\'t find it there.'

    def refuses(self, name, kind):
        """Say to the model why a title of another kind isn't the one."""
        return (
            f'They said "{self.verb}", so it is a {self.words}, and {name} is a {kind}. Take one that fits, '
            "ask which of those they mean, or say you can't find it there."
        )


def limit(said, name):
    """Return the Limit their verb sets on a title by this name, or None for any kind.

    Every other verb in the message, and every kind it names, is let through too:
    "played the last of us, now watching it" is about a game and a show.
    """
    name = normalize_search_text(name).split()
    sentences = [normalize_search_text(JOINED.sub(" and ", part)).split() for part in SENTENCE_END.split(said or "")]
    used = {word for sentence in sentences for word in sentence}
    (start, size), words = max(((named_in(words, name), words) for words in sentences), key=lambda found: found[0][1])
    after = next((word for word in words[start + size :] if not word.isdigit()), "")
    verb = verb_before(words, start) if size and after not in CLAUSE else None
    if verb is None or (verb in NOTICED and used & WANTED):
        return None
    kinds = {kind for word in used for kind in VERBS.get(word, ())} | {kind for kind, names in KINDS.items() if used & names}
    return Limit(verb, tuple(kind for kind in KINDS if kind in kinds))


def named_in(words, name):
    """Return where the longest stretch of a name begins in these words, and its length.

    A name they typed in part is still that name ("death" of Death Stranding), but not
    when only its small words are there.
    """
    found = SequenceMatcher(None, words, name, autojunk=False).find_longest_match()
    stretch = words[found.a : found.a + found.size]
    return (found.a, found.size) if stretch == name or not SMALL.issuperset(stretch) else (0, 0)


def verb_before(words, start):
    """Return the verb that the name beginning at ``start`` belongs to, or None."""
    joined = False
    for place in range(start - 1, -1, -1):
        word = words[place]
        if word in VERBS and not (place and words[place - 1] in ARTICLES):
            return word
        if word in ELSE or not (joined or word in JOINS or word in SMALL or word.isdigit()):
            return None
        joined = joined or word in JOINS
    return None
