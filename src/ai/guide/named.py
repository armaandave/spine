"""Titles the model knows by name for what they asked, confirmed by their providers.

A length they ask for ("a game i can finish in a weekend") is only as good as what the
providers say of each title: IGDB's time to beat, a book's pages, an album's tracks.
Many titles have none. What it is FOR or how it should feel ("an album for cooking", "a
book for the plane", "with my mom") is not in any provider's list at all. The tool model
then names the titles a friend would hand them for exactly that (and, with a length,
only those it is sure are short), in one call with no thinking and a couple of seconds
to answer. The names are looked for at the provider and taken only when a title of
exactly that name is found, so a name the provider hasn't is dropped, never taken on
trust; its page is read so its own length can confirm it fits. The books are looked for
by name in one Hardcover query and the games in one IGDB query (``bulk``), never a
search for each; only the kinds whose provider isn't rationed are searched for name by
name.
"""

import json
import logging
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

# How many titles of a kind the model names, and how long it has to answer.
NAMES = 8
DEADLINE = 2.0
FAST_TOKENS = 400
# Of how many years back at least half of the names are: what is recent, in every kind.
RECENT_YEARS = 10
# The most names looked for at the providers at once, and how long they have, in all.
MOST_LOOKS = 5
LOOKS_AT_ONCE = 3
LOOK_WAIT = 3.0
# Enough are found: the rest are not waited for. IGDB gives about three lookups (a
# search and a page each) in two seconds; more at once come back empty.
ENOUGH = 4

PROMPT = """you help a media diary app choose titles. you are told which kinds of title are wanted, what the person said, what they want it for or how it should feel (when they said), and for some kinds the longest it may take. for each kind, name the titles a friend who knows the field would put in their hands for exactly that.

output only json: {"titles": {"<kind>": ["title", ...]}}

- up to 8 titles for each kind asked, the best fit first. a title that is truly made for what they want beats one that is only popular: for cooking, music that makes a kitchen move; for a plane, something easy to pick up and put down; for a rainy day, something that feels like one.
- at least half of them released in or after the year in recent_since, and those first: the recent ones, then older ones. a classic only when nothing recent fits as well.
- when a kind has a length (a longest it may take), only titles you are sure take no longer than that; a game's length is its main story at a normal pace. if you are not sure of a title, or of how long it takes, leave it out: fewer is better than a guess, and none is fine.
- the title exactly as it was released: no year, no maker, no edition.
- one entry of a series, never a compilation or a bundle.
- only titles you are sure exist. never a title that is merely new and big this week."""


def ask(asked, said="", occasion=""):
    """Ask the tool model for titles it knows fit: {kind: [names]}, {} on a failure.

    ``asked`` is {kind: the longest it may take, in words ("" for any length)}; ``said``
    is what they said, and ``occasion`` what they want it for or how it should feel.
    """
    since = timezone.localdate().year - RECENT_YEARS
    body = {"asked": {kind: limit or "any length" for kind, limit in asked.items()}, "said": said[:300], "recent_since": since}
    if occasion:
        body["for"] = occasion[:200]
    user = json.dumps(body)
    messages = [{"role": "system", "content": PROMPT}, {"role": "user", "content": user}]
    try:
        reply = model_api.collect(
            model_api.stream(
                messages,
                None,
                model=settings.AI_MODEL,
                client=model_api.warm_client(),
                deadline=monotonic() + DEADLINE,
                max_tokens=FAST_TOKENS,
                temperature=0.2,
                response_format={"type": "json_object"},
                reasoning=voice.FALLBACK_EFFORT,
            ),
        )
        body = json.loads(reply.text)
    except (model_api.ModelError, ValueError):
        return {}
    named = body.get("titles") if isinstance(body, dict) else None
    if not isinstance(named, dict):
        return {}
    found = {}
    for kind in asked:
        names = named.get(kind)
        if isinstance(names, list):
            found[kind] = list(dict.fromkeys(name.strip() for name in names if isinstance(name, str) and 0 < len(name.strip()) <= 120))[:NAMES]
    return found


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
    has only under other names, is none: the name was a guess. A book while Hardcover
    can't be asked is looked for at Open Library.
    """
    if kind == "book" and not bulk.available("hardcover"):
        return at_open_library(name)
    wanted = normalize_search_text(name)
    steps = media_service.search_all_media_steps(media_types=[kind], query=name, first_wait=LOOK_WAIT, request=request, user=user)
    try:
        first = next(steps)
    except (StopIteration, provider_services.SearchSuperseded):
        return None
    finally:
        steps.close()
    return next((row for row in first["results"] if row.get("ref") and normalize_search_text(row.get("display_title") or row.get("title")) == wanted), None)


def as_row(row):
    """Return a search row as the discover Row the guide stores a title from."""
    ref = row["ref"]
    title = row.get("display_title") or row.get("title") or ""
    return discover.Row(ref["media_type"], ref["source"], str(ref["media_id"]), title, row.get("image_url") or row.get("poster_url") or "", None, (), 0.0, 0, row.get("pages"))


def page_of(row):
    """Return the provider's page for a row the search found, or None."""
    ref = row["ref"]
    try:
        return provider_services.get_media_metadata(ref["media_type"], ref["media_id"], ref["source"])
    except Exception:  # noqa: BLE001 - a page that can't be had is a length not known.
        return None


def look(user, request, kind, name):
    """Find one named title and its page, beside the others: (row, page) or None."""
    try:
        # A rate limit is never waited out: a turn is waiting on this.
        with provider_services.patience(LOOK_WAIT):
            row = find(user, request, kind, name)
            return (row, page_of(row)) if row else None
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
