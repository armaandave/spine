"""The providers' pages a change needs, read before its transaction opens.

A title saved for the first time is made from its provider's page, and where they are in
a show is worked out from its list of episodes. Asked for inside the dry run or the
check, a slow provider would hold a transaction open, and anybody else saving the same
title would wait for it too (TV-705). What is read here stays cached for a day, so the
run that follows asks nobody.
"""

from concurrent.futures import ThreadPoolExecutor, wait
from contextlib import suppress

from django.db import connection

from ai import tools
from ai.guide import was
from ai.guide.cards import LIST_TOOLS
from api.serializers.common import find_item
from app import anime_listing, tv_listing
from app.models import MediaTypes
from app.providers import services as provider_services

# The longest a change waits for its titles' pages, all read at once.
PAGES_WAIT = 8.0
POOL = ThreadPoolExecutor(max_workers=6, thread_name_prefix="guide-page")
# The kinds whose saves read the page of a title that is stored too.
READ_EACH_TIME = tools.SINGLE_TYPES | {MediaTypes.BOOK.value}
EPISODIC = (MediaTypes.TV.value, MediaTypes.ANIME.value)


def read_ahead(calls):
    """Read what these calls need; return the first whose page didn't come in time.

    A page that a provider refuses is left to the run, which says why.
    """
    reads, shows = {}, {}
    for call in calls:
        if not call["args"].get("title"):
            continue
        try:
            ref, show = was.ref_of(call), tools.show_ref(call["args"])
        except tools.ToolError:
            # The call itself will fail the same way, and say why.
            continue
        if needs_page(call, ref):
            reads[POOL.submit(read_page, ref)] = call
        if show["media_type"] in EPISODIC and call["tool"] not in LIST_TOOLS:
            shows[show["media_type"], show["media_id"]] = show
    late = wait(reads, timeout=PAGES_WAIT).not_done
    if late:
        return next(call for read, call in reads.items() if read in late)
    for show in shows.values():
        read_episodes(show)
    return None


def needs_page(call, ref):
    """Return whether saving a call reads its title's page: a new title always does."""
    if find_item(ref) is None:
        return True
    only_a_heart = call["tool"] == "rate" and call["args"].get("stars") is None
    return ref["media_type"] in READ_EACH_TIME and call["tool"] not in LIST_TOOLS and not only_a_heart


def read_page(ref):
    """Read a title's page, a season's or an episode's, which keeps it cached."""
    season = ref.get("season_number")
    try:
        with provider_services.patience(PAGES_WAIT):
            provider_services.get_media_metadata(
                ref["media_type"],
                ref["media_id"],
                ref["source"],
                None if season is None else [season],
                ref.get("episode_number"),
            )
    finally:
        connection.close()


def read_episodes(show):
    """Read which episodes a show or an anime has, which its progress is made from."""
    item = find_item(show)
    with provider_services.patience(PAGES_WAIT), suppress(*tv_listing.PROVIDER_FAILURES, tv_listing.TVDetailsUnavailable):
        if item is not None:
            (tv_listing if show["media_type"] == MediaTypes.TV.value else anime_listing).get_listing(item)
        elif show["media_type"] == MediaTypes.TV.value:
            page = provider_services.get_media_metadata(show["media_type"], show["media_id"], show["source"])
            seasons = [season["season_number"] for season in page["related"]["seasons"]]
            provider_services.get_media_metadata("tv_with_seasons", show["media_id"], show["source"], seasons)
