"""The lists a title is in: Spine's featured ones, and the community's.

A fixed number of queries however many lists there are, and only the titles around this
one are read, so a list of a thousand costs what a list of ten does.
"""

import re

from django.db.models import (
    Case,
    Count,
    Exists,
    F,
    Max,
    OuterRef,
    Q,
    RowRange,
    Sum,
    When,
    Window,
)
from django.utils import timezone
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from api.serializers.common import prime_collection_items, user_summary
from api.services import tracking as tracking_service
from api.views.featured import (
    CARD_POSTER_SIZE,
    _row_window,
    _summary,
    card_payload,
    featured_cards,
    featured_lists,
    is_partial,
)
from api.views.mixins import MediaExposureMixin
from app import exposure
from app.models import Item
from lists.featured import sources
from lists.models import CustomList, CustomListItem, held_media_types
from social.models import Block, Follow, FollowStatus

NEARBY = 7  # the titles a list shows: this one and the ones around it
COMMUNITY_LIMIT = 100
# Ranked by the source's own numbers, which aren't places.
SPINE_NUMBERED = {"criterion-collection"}


class MediaListsView(MediaExposureMixin, APIView):
    """GET the lists a title is in, as ``{"featured", "community"}``.

    Each is ``{"count", "results"}``. Featured holds the lists Search shows: the ones it
    won first, then its best places, then lists without places. Community holds
    everyone's lists the viewer may browse: the people they follow first, the viewer's
    own last.
    """

    permission_classes = [IsAuthenticated]

    def get(self, request, source, media_type, media_id):
        """Return both groups, empty for a title no one has added."""
        item = Item.objects.filter(
            source=source,
            media_type=media_type,
            media_id=media_id,
            season_number=tracking_service.int_param(request.query_params.get("season_number"), "season_number"),
            episode_number=tracking_service.int_param(request.query_params.get("episode_number"), "episode_number"),
        ).first()
        if item is None:
            nothing = {"count": 0, "results": []}
            return Response({"featured": nothing, "community": nothing})

        now = timezone.now()
        holding = CustomListItem.objects.filter(item=item).values("custom_list")
        cards = featured_cards(
            now,
            featured_lists().filter(list_type=CustomList.ListType.MEDIA, id__in=holding).prefetch_related(None),
        )
        lists = community_lists(request.user).filter(id__in=holding)
        community_count = lists.count()
        community = list(lists[:COMMUNITY_LIMIT])

        community_ids = [custom_list.id for custom_list in community]
        around = _titles_around(item, [*(card.custom_list.id for card in cards), *community_ids])
        prime_collection_items([row.item for spot in around.values() for row in spot.rows], request.user)
        held = held_media_types(community_ids)

        featured = [
            _featured_row(card, around[card.custom_list.id], request, now)
            for card in sorted(cards, key=lambda card: _featured_order(card, around[card.custom_list.id]))
            if not is_partial(card.definition, card.sync, around[card.custom_list.id].size)
        ]
        return Response({
            "featured": {"count": len(featured), "results": featured},
            "community": {
                "count": community_count,
                "results": [
                    _community_row(custom_list, around[custom_list.id], held.get(custom_list.id, []), request)
                    for custom_list in community
                ],
            },
        })


def community_lists(viewer):
    """Return everyone's media lists that ``viewer`` may browse, in the order shown.

    The rule is ``_lists_visible_to``'s, for every owner at once. Featured lists, and
    ones the featured engine wrote but doesn't show, aren't the community's.
    """
    blocked = Block.objects.filter(
        Q(blocker=viewer, blocked=OuterRef("owner")) | Q(blocker=OuterRef("owner"), blocked=viewer),
    )
    followed = Follow.objects.filter(from_user=viewer, to_user=OuterRef("owner"), status=FollowStatus.ACCEPTED)
    helps_edit = CustomList.collaborators.through.objects.filter(customlist_id=OuterRef("pk"), user_id=viewer.pk)
    return (
        CustomList.objects.filter(
            list_type=CustomList.ListType.MEDIA,
            is_featured=False,
            featured_sync__isnull=True,
        )
        .annotate(followed=Exists(followed), helps_edit=Exists(helps_edit))
        .filter(
            Q(owner=viewer)
            | Q(helps_edit=True)
            | Q(visibility=CustomList.Visibility.PUBLIC) & (Q(owner__profile_private=False) | Q(followed=True)),
            ~Exists(blocked),
        )
        .annotate(closeness=Case(When(owner=viewer, then=2), When(followed=True, then=0), default=1))
        .select_related("owner")
        .order_by("closeness", "-updated_at", "-id")
    )


class _Spot:
    """Where a title stands in one list, and the titles around it.

    A title a list repeats (Succession, for each Emmy) stands at its first row: its
    newest win.
    """

    def __init__(self, item, rows):
        self.mine = next(row for row in rows if row.item_id == item.id)
        self.size = self.mine.size
        first = max(1, min(self.mine.row - NEARBY // 2, self.size - NEARBY + 1))
        self.rows = [row for row in rows if first <= row.row < first + NEARBY]
        self.before = first - 1

    @property
    def index(self):
        return self.mine.row - self.before - 1


def _titles_around(item, list_ids):
    """Return ``{list_id: _Spot}`` for lists that hold ``item``, in one query."""
    by_list = {"partition_by": [F("custom_list_id")]}
    row = _row_window("custom_list_id")
    rows = (
        CustomListItem.objects.filter(
            custom_list_id__in=list_ids,
            item__media_type__in=exposure.media_types(),
        )
        .select_related("item")
        .annotate(
            row=row,
            size=Window(Count("id"), **by_list),
            last_position=Window(Max("position"), **by_list),
            near=Window(
                Sum(Case(When(item=item, then=1), default=0)),
                **by_list,
                order_by=row.order_by.get_source_expressions(),
                frame=RowRange(start=1 - NEARBY, end=NEARBY - 1),
            ),
        )
        .filter(near__gt=0)
        .order_by("custom_list_id", "row")
    )
    found = {}
    for list_item in rows:
        found.setdefault(list_item.custom_list_id, []).append(list_item)
    return {list_id: _Spot(item, list_rows) for list_id, list_rows in found.items()}


def _won(card, spot):
    """Return whether the title won: one of a list's winners, or a nominee that won."""
    if card.kind != "award" or card.custom_list.is_ranked:
        return False
    return not card.definition.live_windows or spot.mine.mark == CustomListItem.Mark.WON


def _year_won(card, spot):
    """Return the year of a win: the row's own, or its one-year list's."""
    edition = card.sync.edition if card.sync else ""
    return next((value for value in (spot.mine.fact, edition) if re.fullmatch(r"\d{4}", value)), None)


def _featured_place(card, spot):
    """Return ``(place, how many places the list has)``, or None without places."""
    if not card.custom_list.is_ranked or (card.definition and card.definition.key in SPINE_NUMBERED):
        return None
    mine = spot.mine
    place = mine.shown_rank if mine.shown_rank is not None else mine.position
    # A list missing a few of its titles still goes down to its last place.
    return (place, max(spot.size, spot.mine.last_position)) if place is not None else None


def _featured_order(card, spot):
    if _won(card, spot):
        return (0, 0, 0, card.position, card.custom_list.id)
    if found := _featured_place(card, spot):
        place, places = found
        return (1, place, -places, card.position, card.custom_list.id)
    return (2, 0, 0, card.position, card.custom_list.id)


def _featured_row(card, spot, request, now):
    custom_list, definition = card.custom_list, card.definition
    won = _won(card, spot)
    place, places = _featured_place(card, spot) or (None, None)
    return {
        **_row(custom_list, spot, request, media_types=list(card.media_types)),
        # The source's icon stands beside it, so the name needn't say it again.
        "name": (
            sources.name_without_source(custom_list.name, definition.source_name)
            if definition and not definition.live_windows
            else custom_list.name
        ),
        "place": place,
        "places": places,
        "won": won,
        "year_won": _year_won(card, spot) if won else None,
        "featured": card_payload(card, request, items_count=spot.size, now=now),
    }


def _community_row(custom_list, spot, media_types, request):
    return {
        **_row(custom_list, spot, request, media_types=media_types),
        "place": spot.mine.row if custom_list.is_ranked else None,
        "places": spot.size if custom_list.is_ranked else None,
        "owner": user_summary(custom_list.owner, request=request),
    }


def _row(custom_list, spot, request, *, media_types):
    return {
        "id": custom_list.id,
        "name": custom_list.name,
        "media_types": media_types,
        "items_count": spot.size,
        "items": [_summary(row, request, poster_size=CARD_POSTER_SIZE) for row in spot.rows],
        "index": spot.index,  # this title's place in `items`
        "before": spot.before,  # how many titles come before `items` in the list
    }
