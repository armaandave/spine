"""Short games, books and albums the model knows by name, confirmed by their providers.

A length they ask for ("a game i can finish in a weekend") is only as good as what the
providers say of each title: IGDB's time to beat, a book's pages, an album's tracks.
Many titles have none. The tool model then names the ones it is sure are short, in one
call with no thinking and a couple of seconds to answer. The names are looked for at the
provider and taken only when a title of exactly that name is found, so a name the
provider hasn't is dropped, never taken on trust; its page is read so its own length
can confirm it fits. The books are looked for by name in one Hardcover query and the
games in one IGDB query (``bulk``), never a search for each; only a kind whose provider
isn't rationed, albums, is searched for name by name.
"""

import json
import logging
from concurrent.futures import ThreadPoolExecutor, as_completed
from time import monotonic

from django.conf import settings
from django.db import connection
from django.utils import timezone

from ai import model_api
from ai.guide import bulk, discover, voice
from api.services import media as media_service
from app.providers import services as provider_services
from app.providers.search_rank import normalize_search_text

logger = logging.getLogger(__name__)

# How many titles of a kind the model names, and how long it has to answer.
NAMES = 8
DEADLINE = 2.0
FAST_TOKENS = 300
# The most names looked for at the providers at once, and how long they have, in all.
MOST_LOOKS = 5
LOOKS_AT_ONCE = 3
LOOK_WAIT = 3.0
# Enough are found: the rest are not waited for. IGDB gives about three lookups (a
# search and a page each) in two seconds; more at once come back empty.
ENOUGH = 4

PROMPT = """you help a media diary app find short titles. you are told which kinds of title are wanted, each with the longest it may take. for each kind, name titles you are sure are well regarded and take no longer than that.

output only json: {"titles": {"<kind>": ["title", ...]}}

- up to 8 titles for each kind asked, the best known first.
- the recent ones first: those released in or after the year given for that kind in recent_since. only when there are fewer than 8 of those, older ones fill the rest.
- a game's length is its main story at a normal pace.
- only titles you are sure exist and are sure fit the length. if you are not sure of a title, or of how long it takes, leave it out: fewer is better than a guess, and none is fine.
- the title exactly as it was released: no year, no maker, no edition.
- one entry of a series, never a compilation or a bundle."""


def ask(asked):
    """Ask the tool model for titles it knows fit: {kind: [names]}, {} on a failure.

    ``asked`` is {kind: the longest it may take, in words}.
    """
    since = {kind: timezone.localdate().year - discover.NEWER_YEARS.get(kind, discover.NEWER_YEARS_DEFAULT) for kind in asked}
    user = json.dumps({"asked": asked, "recent_since": since})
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


def find(user, request, kind, name):
    """Return the app's search row for the title of exactly this name, or None.

    The row is the first of the ranked search the app's own Search gives, so of two
    titles by one name it is the better known. A title the provider doesn't have, or
    has only under other names, is none: the name was a guess.
    """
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


def candidates(user, request, asked):
    """Return [(row, page)] of the titles the model names that the providers have.

    Run beside the rest of a suggestion: the names are asked for, then looked for at
    the providers, and what is found in the time there is is what comes back. Books and
    games are found by name, all of them in one request; a game's time to
    beat is read afterwards, with the rest of the suggestion's.
    """
    names = ask(asked)
    found = []
    for kind in bulk.KINDS.values():
        found += [(bulk.search_row(page), page) for page in bulk.find(kind, names.get(kind) or [])]
    found += searched(user, request, [(kind, name) for kind, titles in names.items() if kind not in bulk.KINDS.values() for name in titles][:MOST_LOOKS])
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
