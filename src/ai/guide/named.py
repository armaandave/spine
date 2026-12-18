"""Titles the model knows by name for what they asked, confirmed by their providers.

A length they ask for ("a game i can finish in a weekend") is only as good as what the
providers say of each title: IGDB's time to beat, a book's pages, an album's tracks.
Many titles have none. What it is FOR or how it should feel ("an album for cooking", "a
book for the plane", "with my mom") is not in any provider's list at all. The model then
names the titles a friend would hand them for exactly that (and, with a length, only
those it is sure are short), in one call with little thinking and a couple of seconds to
answer. It is the model that writes his words: the tool model, asked the same, names
grunge to cook to and 500 pages for a plane. The names are looked for at the provider
and taken only when a title of exactly that name is found (an album's by its artist
too), so a name the provider hasn't is dropped, never taken on trust; its page is read
so its own length can confirm it fits. The books are looked for by name in one Hardcover
query and the games in one IGDB query (``bulk``), never a search for each; only the
kinds whose provider isn't rationed are searched for name by name.
"""

import json
import logging
import re
from concurrent.futures import ThreadPoolExecutor, as_completed
from itertools import zip_longest
from time import monotonic

from django.conf import settings
from django.db import connection
from django.utils import timezone

from ai import model_api
from ai.guide import bulk, discover, voice
from api.services import media as media_service
from app.providers import openlibrary
from app.providers import services as provider_services
from app.providers.search_rank import normalize_search_text

logger = logging.getLogger(__name__)

# How many titles of a kind the model names: of the one kind asked for, and of each when
# there are more (they share its time). And how long it has to answer.
NAMES = 6
NAMES_EACH = 3
DEADLINE = 3.2
FAST_TOKENS = 500
# Of how many years back at least half of the names are: what is recent, in every kind.
RECENT_YEARS = 10
# The most names looked for at the providers at once, and how long they have, in all.
MOST_LOOKS = 6
LOOKS_AT_ONCE = 6
LOOK_WAIT = 2.2
# Enough are found: the rest are not waited for.
ENOUGH = 5

PROMPT = """you help a media diary app choose titles. you are told which kinds of title are wanted, what the person said, what they want it for or how it should feel (when they said), and for some kinds the longest it may take. for each kind, name the titles a friend who knows the field would put in their hands for exactly that.

output one json object and nothing else, not even a correction after it: {"titles": {"<kind>": ["title", ...]}}. make up your mind before you write an entry.

- up to "each" titles for each kind asked, the best fit first. a title that is truly made for what they want beats one that is only popular: for cooking, music that makes a kitchen move; for a plane, something easy to pick up and put down; for a rainy day, something that feels like one.
- at least half of them released in or after the year in recent_since, and those first: the recent ones, then older ones. a classic only when nothing recent fits as well.
- the title exactly as it was released: no year, no edition, no maker before it.
- music is always written "album | artist".
- when a kind has a length (a longest it may take), end each of its entries with how long that title is, in the same unit: "title | 180" (an album: "album | artist | 41"). think of titles that are known to be that short, not of favorites that happen to fit the mood: one that is longer is thrown away. a game's length is its main story at a normal pace. if you are not sure of a title, or of how long it takes, leave it out: fewer is better than a guess, and none is fine.
- one entry of a series, never a compilation or a bundle.
- only titles you are sure exist. never a title that is merely new and big this week."""


def ask(asked, said="", occasion=""):
    """Ask the model for titles it knows fit: {kind: [names]}, {} on a failure.

    ``asked`` is {kind: the longest it may take, in words ("" for any length)}; ``said``
    is what they said, and ``occasion`` what they want it for or how it should feel.
    """
    since = timezone.localdate().year - RECENT_YEARS
    body = {"asked": {kind: limit or "any length" for kind, limit in asked.items()}, "each": NAMES if len(asked) == 1 else NAMES_EACH, "said": said[:300], "recent_since": since}
    if occasion:
        body["for"] = occasion[:200]
    user = json.dumps(body)
    messages = [{"role": "system", "content": PROMPT}, {"role": "user", "content": user}]
    body = first_object(
        model_api.stream(
            messages,
            None,
            feature="guide-names",
            model=settings.AI_VOICE_MODEL,
            client=model_api.warm_client(),
            deadline=monotonic() + DEADLINE,
            max_tokens=FAST_TOKENS,
            response_format={"type": "json_object"},
            reasoning=voice.EFFORT,
        ),
    )
    named = body.get("titles")
    if not isinstance(named, dict):
        return {}
    found = {}
    for kind, limit in asked.items():
        names = named.get(kind)
        if isinstance(names, list):
            fit = (fitting(name, limit) for name in names if isinstance(name, str) and 0 < len(name.strip()) <= 120)
            found[kind] = list(dict.fromkeys(name for name in fit if name))[:NAMES]
    return found


def first_object(pieces):
    """Return the first JSON object a model writes, as soon as it is whole; or {}.

    It sometimes writes the list, then thinks again and writes it once more: the rest of
    that is not waited for. One that runs out of time has named some titles by then, and
    those count: the list is closed after the last whole one.
    """
    text = ""
    try:
        for piece in pieces:
            text += piece["text"]
            if "}" in piece["text"] and (body := read(text)) is not None:
                pieces.close()
                return body
    except model_api.ModelError:
        logger.info("The names came too late: %d characters of them", len(text))
    # Closed after each quote in turn, the last first, until it reads: a whole title.
    ends = (mark.end() for mark in reversed(list(re.finditer('"', text))))
    return next((body for end in ends if (body := read(text[:end] + "]}}"))), {})


def read(text):
    """Return the JSON object a text begins with, after any words before it, or None."""
    try:
        body, _ = json.JSONDecoder().raw_decode(text[max(text.find("{"), 0) :])
    except ValueError:
        return None
    return body if isinstance(body, dict) else None


def fitting(name, limit):
    """Return an entry of the model's without its length, or "" when that is too long.

    An entry is "title", "album | artist", or either with how long it is at the end when
    a ``limit`` ("200 pages at most") was asked for. The model writes favorites that are
    far longer, and knows it: those are out before any provider is asked of them.
    """
    parts = [part.strip() for part in name.split("|")]
    most = re.search(r"\d+", limit)
    length = re.match(r"\d+", parts[-1]) if most and len(parts) > 1 else None
    if length:
        parts.pop()
        # A length of nothing is one the model doesn't know.
        if not 0 < int(length[0]) <= int(most[0]):
            return ""
    return " | ".join(part for part in parts if part)


def parted(name):
    """Return (title, who made it or "") of an entry: "album | artist", or a title."""
    title, _, maker = name.partition(" | ")
    return title, maker


def at_open_library(name):
    """Return a search row for the book of exactly this name at Open Library, or None.

    For when Hardcover is capped or down: the app's search asks it first and falls back
    here, so nothing is asked of it at all.
    """
    wanted = normalize_search_text(name)
    for result in openlibrary.search(name, 1, timeout=LOOK_WAIT).get("results") or []:
        title = result.get("title") or ""
        # A book found by an edition's name is "Edition: Title": its name is the end.
        if result.get("media_id") and wanted in (normalize_search_text(title), normalize_search_text(title.rsplit(": ", 1)[-1])):
            ref = {"source": result["source"], "media_type": result["media_type"], "media_id": result["media_id"]}
            return {"ref": ref, "display_title": title, "image_url": result.get("image") or ""}
    return None


def find(user, request, kind, name):
    """Return the app's search row for the title of exactly this name, or None.

    The row is the first of the ranked search the app's own Search gives, so of two
    titles by one name it is the better known. A title the provider doesn't have, or
    has only under other names, is none: the name was a guess. An album is looked for
    with its artist, for many share a name, and is theirs. A book while Hardcover can't
    be asked is looked for at Open Library.
    """
    title, maker = parted(name)
    if kind == "book" and not bulk.available("hardcover"):
        return at_open_library(title)
    wanted, by = normalize_search_text(title), normalize_search_text(maker)
    steps = media_service.search_all_media_steps(media_types=[kind], query=f"{title} {maker}".strip(), first_wait=LOOK_WAIT, request=request, user=user)
    try:
        first = next(steps)
    except (StopIteration, provider_services.SearchSuperseded):
        return None
    finally:
        steps.close()
    theirs = [row for row in first["results"] if row.get("ref") and called(row) == wanted and by in normalize_search_text(row.get("subtitle"))]
    # The album itself before an anniversary edition of it.
    return min(theirs, key=lambda row: normalize_search_text(row.get("display_title") or row.get("title")) != wanted, default=None)


def called(row):
    """Return what a search row's title is called, as names are compared.

    An album is called the same in any edition ("Heaven or Las Vegas (Remastered)"),
    and a single is not an album of its name.
    """
    title = row.get("display_title") or row.get("title") or ""
    if row["ref"]["media_type"] == "music":
        title = "" if (row.get("subtitle") or "").endswith("Single") else re.sub(r"\s*[(\[].*$", "", title) or title
    return normalize_search_text(title)


def as_row(row):
    """Return a search row as the discover Row the guide stores a title from."""
    ref = row["ref"]
    title = row.get("display_title") or row.get("title") or ""
    day = discover.day_of(row.get("release_date"))
    return discover.Row(ref["media_type"], ref["source"], str(ref["media_id"]), title, row.get("image_url") or row.get("poster_url") or "", day, (), 0.0, 0, row.get("pages"))


def page_of(row):
    """Return the provider's page for a row the search found, or None."""
    ref = row["ref"]
    try:
        return provider_services.get_media_metadata(ref["media_type"], ref["media_id"], ref["source"])
    except Exception:  # noqa: BLE001 - a page that can't be had is a length not known.
        return None


def look(user, request, kind, name):
    """Find one named title and its page, beside the others: (row, page) or None.

    An album's page is not read: its row says when it came out, and a length asked for
    reads the page later, with the others'.
    """
    try:
        # A rate limit is never waited out: a turn is waiting on this.
        with provider_services.patience(LOOK_WAIT):
            row = find(user, request, kind, name)
            return (row, None if kind == "music" else page_of(row)) if row else None
    except Exception:  # noqa: BLE001 - a search that fails is a title not found.
        logger.warning("Looking for the %s %r failed", kind, name, exc_info=True)
        return None
    finally:
        connection.close()


def candidates(user, request, asked, said="", occasion=""):
    """Return [(row, page)] of the titles the model names that the providers have.

    Run beside the rest of a suggestion: the names are asked for, then looked for at
    the providers, and what is found in the time there is is what comes back. Books and
    games are found by name, all of them in one request; a game's time to
    beat is read afterwards, with the rest of the suggestion's.
    """
    names = ask(asked, said, occasion)
    found = []
    lists = []
    for provider, kind in bulk.KINDS.items():
        titles = names.get(kind) or []
        found += [(bulk.search_row(page), page) for page in bulk.find(kind, titles)]
        if titles and kind == "book" and not bulk.available(provider):
            # Capped or down: the books are looked for at Open Library, name by name.
            lists.append([(kind, name) for name in titles])
    # One name of each kind in turn, so no kind takes all the looks.
    lists += [[(kind, name) for name in titles] for kind, titles in names.items() if kind not in bulk.KINDS.values()]
    turns = [pair for group in zip_longest(*lists) for pair in group if pair][:MOST_LOOKS]
    found += searched(user, request, turns)
    refs = set()
    # One of each title: two names can be one title.
    return [pair for pair in found if not ((key := (pair[0]["ref"]["source"], str(pair[0]["ref"]["media_id"]))) in refs or refs.add(key))]


def searched(user, request, wanted):
    """Return [(row, page)] of the titles of these (kind, name) that a search finds.

    One search for each name, all at once: for the providers that are not rationed.
    """
    if not wanted:
        return []
    pool = ThreadPoolExecutor(max_workers=LOOKS_AT_ONCE, thread_name_prefix="guide-named")
    try:
        futures = [pool.submit(look, user, request, kind, name) for kind, name in wanted]
        done = []
        try:
            for future in as_completed(futures, timeout=LOOK_WAIT):
                if future.result():
                    done.append(future)
                if len(done) >= ENOUGH:
                    break
        except TimeoutError:
            pass
        return [future.result() for future in futures if future in done]
    finally:
        pool.shutdown(wait=False, cancel_futures=True)
