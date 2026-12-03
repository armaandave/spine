"""Quick replies while he thinks: what they'd say to steer a suggestion, at once.

A message that asks for something to watch is answered after a few seconds, so the
screen shows replies that steer it at once. A plain ask ("what should i watch tonight")
gets a preset bucket by hour and kind of title. A message with something in it
("anything like severance", "i want a horror") also asks a small fast model, and uses
its replies only if they come in time, before anything is shown: replies never change
under a finger. The prompt, the wording rules and the buckets were measured in
spine-notes/ai-chat/round-2/fast/RESULTS.md.
"""

import json
import logging
import re
from concurrent.futures import ThreadPoolExecutor
from time import monotonic

from django.conf import settings

from ai import model_api
from ai.guide import replies

logger = logging.getLogger(__name__)

# How long the fast model has before the bucket is shown instead.
DEADLINE = 0.65
FAST_TOKENS = 400
# The fast model is asked through the hosts that don't keep what they're sent.
PROVIDERS = {"order": ["groq", "cerebras"], "only": ["groq", "cerebras"], "allow_fallbacks": False, "zdr": True}
# Calls that wait on a model API and nothing else, so they run beside the turn.
POOL = ThreadPoolExecutor(max_workers=8, thread_name_prefix="guide")

# The prompt the fast model is given, word for word.
PROMPT = """you write the quick-reply chips for a chat inside a media diary app. a friendly character answers the person. the person just sent a message. while the answer loads, the screen shows chips the person can tap to steer it. a chip is what the PERSON would say, never the character.

output only json: {"kind": "<kind>", "options": ["...", ...]}

kind:
log = logging or rating a title ("log dune", "just finished the bear")
progress = where they are in something ("im on ep 4", "started elden ring")
shelf = planning, dropping or pausing a title
list = making or editing a list
ask_title = asking about one title ("is severance good")
my_titles = wants to see their own titles (what they watched, rated, own)
count = wants a number or a stat (how many)
suggest = wants a recommendation, or is steering one ("something shorter")
words = anything else: opinions, venting, thanks, greetings, jokes, undo

options: 0 to 4 chips, each 1 to 4 words and 16 characters or fewer, lowercase, no punctuation, all different. the examples below only show the format: fit the chips to THIS message, media and time.
- [] whenever the message is complete or chips would not help: opinions, thanks, venting, greetings, "log dune 4.5", "add parasite to my watchlist", "drop the bachelor", "im on ep 6 of andor".
- suggest: 3 or 4 chips that narrow the pick: how long, what mood, how new, or one step off what they named ("anything like severance" -> darker, funnier, newer). chips fit the chosen media:
  movies: short one, long epic, make me cry, mind bending, date night
  tv: one season, a binge, new show, limited series
  anime: short anime, new this season, action, cozy
  books: quick read, page turner, thriller, fantasy, nonfiction, cozy
  games: short session, co-op, story heavy, chill, hard
  music: new music, an album, to focus, to wind down, upbeat
  all: one chip may name a type (a show, a game).
  always include one freshness chip (new stuff, new release). never offer old stuff: the word "classic" is banned. never offer another media type unless media is all. after a first answer, chips adjust it (shorter, newer, lighter, scarier).
- log or progress missing one piece: chips for that piece ("5 stars", "4 stars", "just log it" / "just started", "halfway", "finished").
- ask_title: what they would ask next ("is it good", "who's in it", "plan it", "log it"), never the thing they just asked.
- my_titles or count: a way to slice it ("this year", "top rated", "last month", "by month").
- the app cannot do: where to stream, trailers, buying, reminders, sharing. never offer those.
- no filler: never "thanks", "something else", "tell me more", "ok".

examples (format only):
media: games | time: day | last: - | message: recommend me a game
{"kind":"suggest","options":["short session","co-op","new release","story heavy"]}
media: movies | time: night | last: what should i watch / watch heat, its tense / | message: something lighter
{"kind":"suggest","options":["make me laugh","feel good","new stuff","under 90 min"]}
media: all | time: day | last: - | message: just finished the bear
{"kind":"log","options":["5 stars","4 stars","3 stars","just log it"]}
media: movies | time: day | last: - | message: log dune 4.5
{"kind":"log","options":[]}
media: tv | time: night | last: - | message: is severance good
{"kind":"ask_title","options":["is it good","who's in it","plan it"]}
media: all | time: day | last: - | message: i hated the notebook
{"kind":"words","options":[]}
media: tv | time: night | last: - | message: put the bachelor on pause
{"kind":"shelf","options":[]}
media: tv | time: day | last: - | message: im on ep 6 of andor
{"kind":"progress","options":[]}
media: movies | time: day | last: - | message: add heat to my best of the 90s list
{"kind":"list","options":[]}"""

# The kinds of message, first match wins; only those that ask for a suggestion are
# steered.
KINDS = [
    ("log", r"\b(log|rate|rated|gave|give)\b.*(\d|star)|\b(\d(\.5)?|star)s?\b.*\b(log|rate)"),
    ("progress", r"\b(ep|episode|chapter|issue|page|season|level|ch)\s*\d+|\b\d+\s*%"),
    ("list", r"\blists?\b"),
    (
        "shelf",
        r"\b(watchlist|backlog|add .{1,40} to my|drop|dropped|pause|put .{1,40} on hold|plan to|planning)\b",
    ),
    ("count", r"\bhow many\b|\bstats?\b|\bhow much\b"),
    (
        "my_titles",
        r"\b(what|which)\b.*\b(did i|have i|i've|ive)\b|\bmy (top|best|highest|favou?rite|recent|last)\b|\bwhats my\b",
    ),
    (
        "tweak",
        r"\b(shorter|longer|newer|funnier|scarier|lighter|darker|another one|different one|something else)\b",
    ),
    (
        "similar",
        r"\b(anything|something|stuff|shows?|movies?|games?|books?|music) (like|similar to) \w+|\bsimilar to\b",
    ),
    (
        "suggest",
        r"\b(recommend|suggest|what should i|what to (watch|read|play|listen)|something (to|for|like)|anything"
        r"|bored|got any|in the mood|play something|surprise|whats a good|what'?s a good|any good"
        r"|i want to (watch|read|play|listen)|want something)\b|^(more )?like \w+",
    ),
]
KINDS = [(kind, re.compile(pattern, re.IGNORECASE)) for kind, pattern in KINDS]
STEERED = ("suggest", "tweak", "similar")
# An ask with nothing in it to steer by: the bucket is as good as anything.
PLAIN_ASK = re.compile(
    r"^(hey |ok |so )?("
    r"what should i (watch|read|play|listen to)( tonight| today| now| next)?"
    r"|(recommend|suggest)( me)?( something| a (movie|film|show|game|book|album|anime|manga))?"
    r"( to (watch|read|play|listen to))?( tonight| today)?"
    r"|(im|i'm|i am) bored"
    r"|something to (watch|read|play|listen to)( tonight| today)?"
    r"|(got )?any (recs|recommendations|suggestions)"
    r"|play something( good)?"
    r"|what to (watch|read|play|listen to)( tonight| today| next)?"
    r")\??$",
    re.IGNORECASE,
)


def kind_of(message):
    """Return the kind of message this is, or "words" when it fits none."""
    for kind, pattern in KINDS:
        if pattern.search(message):
            return kind
    return "words"


class Steer:
    """The steering replies of one message: a bucket, or the fast model's if in time."""

    def __init__(self, bucket, future=None, started=None):
        """Hold the bucket, and the fast model's answer being waited for, if any."""
        self.bucket = bucket
        self.future = future
        self.started = started or monotonic()
        self.sent = False

    @property
    def waiting(self):
        """Whether a reply is still to be shown: the bucket, or the model's."""
        return not self.sent

    @property
    def futures(self):
        """The fast model's call, as a list to wait on."""
        return [self.future] if self.future is not None and not self.future.done() else []

    def time_left(self):
        """Return the seconds the fast model has left, 0 when none or not asked."""
        if self.future is None:
            return 0
        return max(self.started + DEADLINE - monotonic(), 0)

    def due(self):
        """Return the replies to show now, or None when it is too soon to say.

        With no model asked, the bucket is due at once. With one, its replies are due
        when they arrive in time; the bucket, when they fail or time runs out.
        """
        if self.sent:
            return None
        if self.future is None:
            return self.show(self.bucket)
        if self.future.done():
            chips = self.future.result() if self.future.exception() is None else None
            return self.show(replies.as_replies(chips) if chips else self.bucket)
        if self.time_left() <= 0:
            return self.show(self.bucket)
        return None

    def show(self, chips):
        """Mark the replies as shown, and return them."""
        self.sent = True
        return chips

    def cancel(self):
        """Stop waiting: his answer is here, with replies of its own."""
        self.sent = True


def start(message, media_type, hour, last=None):
    """Return the Steer for a message, or None when it isn't asking for a suggestion."""
    if kind_of(message) not in STEERED:
        return None
    bucket = replies.bucket(media_type, hour)
    if not settings.AI_FAST_MODEL or PLAIN_ASK.match(message.strip()):
        return Steer(bucket)
    future = POOL.submit(ask_fast_model, message, media_type, hour, last)
    return Steer(bucket, future)


def ask_fast_model(message, media_type, hour, last):
    """Ask the fast model for steering replies; return their texts, or None if unfit."""
    user = (
        f"media: {replies.media_name(media_type)} | time: {replies.part_of_day(hour)} | "
        f"last: {last or '-'} | message: {message}"
    )
    messages = [{"role": "system", "content": PROMPT}, {"role": "user", "content": user}]
    try:
        reply = model_api.collect(
            model_api.stream(
                messages,
                None,
                model=settings.AI_FAST_MODEL,
                client=model_api.warm_client(),
                deadline=monotonic() + DEADLINE,
                max_tokens=FAST_TOKENS,
                temperature=0.3,
                response_format={"type": "json_object"},
                reasoning={"effort": "low"},
                provider=PROVIDERS,
            ),
        )
        body = json.loads(reply.text)
    except (model_api.ModelError, ValueError):
        return None
    if not isinstance(body, dict) or body.get("kind") != "suggest":
        return None
    chips = replies.clean(body.get("options"), media_type=media_type)
    return chips if len(chips) >= 2 else None
