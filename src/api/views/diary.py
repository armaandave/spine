from django.contrib.auth import get_user_model
from django.db.models import Prefetch, Q
from django.shortcuts import get_object_or_404
from rest_framework import status
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from api.pagination import StandardResultsSetPagination
from api.permissions import can_view_user_profile, users_blocked
from api.serializers.common import (
    prime_viewer_state,
    user_summary,
)
from api.serializers.diary import DiaryEntryWriteSerializer
from api.services import diary as diary_service
from api.services import filters as filter_service
from api.services import sharing
from api.services import stats as stats_service
from api.services import tracking as tracking_service
from api.services.social import set_like
from app import anime_tracking, exposure, tv_tracking
from app.curation import curated_prefetches
from app.models import CustomBackdropPreference, CustomPosterPreference, DiaryEntry
from app.services import delete_diary_entry
from social.models import ContentLike, ShareLink
from streaming import filters as streaming_filters


class DiaryListView(APIView):
    """List or create diary entries."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        return self.list_response(request, request.user, DiaryEntry.objects.filter(user=request.user))

    def list_response(self, request, owner, entries):
        """Return a filtered page of ``entries``, owner's logs the viewer may see."""
        viewer_posters = CustomPosterPreference.objects.filter(user=request.user)
        viewer_backdrops = CustomBackdropPreference.objects.filter(user=request.user)
        entries = (
            entries.filter(item__media_type__in=exposure.media_types())
            .select_related("item", "user")
            .prefetch_related(
                "tags",
                Prefetch(
                    "item__customposterpreference_set",
                    queryset=viewer_posters,
                    to_attr="viewer_custom_poster_preferences",
                ),
                Prefetch(
                    "item__custombackdroppreference_set",
                    queryset=viewer_backdrops,
                    to_attr="viewer_custom_backdrop_preferences",
                ),
                *curated_prefetches("item__"),
            )
            .order_by("-consumed_at", "-id")
        )
        rating_scope_queryset = entries
        item_id = request.query_params.get("item_id")
        tag = request.query_params.get("tag", "").strip().lower()
        has_review = request.query_params.get("has_review") == "true"
        liked = request.query_params.get("liked") == "true"
        # Stats drill-downs (STAT-400): stored values only, TV matched through the show.
        skip_backfill = bool(filter_service.bool_param(request.query_params, "skip_backfill"))
        tv_rollup = bool(filter_service.bool_param(request.query_params, "tv_rollup"))
        if item_id:
            entries = entries.filter(filter_service.diary_item_q(item_id, tv_rollup=tv_rollup))
        if tag:
            entries = entries.filter(tags__name=tag)
        if has_review:
            entries = entries.filter(Q(review__gt="") | Q(review_title__gt=""))
        if liked:
            entries = entries.filter(liked=True)
        if not skip_backfill:
            filter_service.ensure_filter_metadata(entries, request.query_params)
        entries = filter_service.apply_item_filters(
            entries,
            filter_service.item_filter_params(request.query_params),
        )
        entries = filter_service.apply_diary_drilldown_filters(
            entries,
            request.query_params,
            owner=owner,
        )
        entries = filter_service.apply_stats_count_filters(
            entries,
            request.query_params,
            owner=owner,
            viewer=request.user,
        )
        entries = filter_service.apply_rating_range(entries, request.query_params, "rating")
        entries = filter_service.apply_diary_date_range(entries, request.query_params, owner=owner)
        entries = filter_service.apply_user_status_filter(
            entries,
            owner,
            request.query_params.get("status"),
        )
        entries, streaming = streaming_filters.apply_service_filter(
            entries,
            request.query_params,
            user=request.user,
            request=request,
        )
        entries = filter_service.order_queryset(
            entries,
            request.query_params,
            your_rating_field="rating",
            default_sort="consumed_at",
            extra_sorts={"consumed_at": "consumed_at", "created_at": "created_at"},
            # Same-day logs go latest-logged first. Imports keep their export's row
            # order; logs made in Spine have none and count as logged after them.
            tiebreaks={"consumed_at": ("import_source_order", "id")},
            rating_scope_queryset=rating_scope_queryset,
        )

        paginator = StandardResultsSetPagination()
        page = list(paginator.paginate_queryset(entries, request, view=self))
        diary_service.prime_diary_likes(page, request.user)
        diary_service.prime_show_titles(page)
        prime_viewer_state([entry.item for entry in page], request.user)
        response = paginator.get_paginated_response(
            [
                diary_service.diary_payload(entry, request=request, viewer=request.user)
                for entry in page
            ],
        )
        if streaming is not None:
            response.data["streaming"] = streaming
        response.data.update(filter_service.every_row(entries, request.query_params, "item_id", "rating"))
        return response

    def post(self, request):
        serializer = DiaryEntryWriteSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        ref = serializer.validated_data.get("ref")
        if ref:
            exposure.require_media_type(ref["media_type"])
        entry = diary_service.create_entry(request.user, serializer.validated_data)
        tv_write = getattr(entry, "tv_write", None)
        anime_write = getattr(entry, "anime_write", None)
        entry = DiaryEntry.objects.select_related("item", "user").prefetch_related("tags").get(id=entry.id)
        payload = diary_service.diary_payload(entry, request=request, viewer=request.user, include_tv_log=True)
        if tv_write is not None:
            # A TV log's response adds the show's state, the log target's season and
            # episode, and what the log finished or left unwatched (plan 2.3.7).
            payload.update(diary_service.tv_write_payload(tv_write, serializer.validated_data, created=True))
        if anime_write is not None:
            payload.update(diary_service.anime_write_payload(anime_write, created=True))
        return Response(payload, status=status.HTTP_201_CREATED)


def viewer_sees(entry, viewer):
    """Return whether the viewer may see the log in the app.

    The diary list's rule: their profile, and an accepted follow for a followers-only
    log.
    """
    if entry.user_id == viewer.id:
        return True
    if not can_view_user_profile(viewer, entry.user):
        return False
    return stats_service.visible_diary_entries(user=entry.user, viewer=viewer).filter(id=entry.id).exists()


def with_share(payload, entry, request):
    """Add whether the viewer may share the log, and its link once it has one.

    The log's own page only, so list payloads stay as they are.
    """
    shareable = diary_service.can_share(entry, request.user)
    links = ShareLink.objects.filter(entry=entry).select_related("user")
    link = links.first() if shareable else None
    payload["can_share"] = shareable
    payload["share_url"] = sharing.url(link, request) if link is not None else None
    return payload


class DiaryDetailView(APIView):
    """Read, update, or delete a diary entry."""

    permission_classes = [IsAuthenticated]

    def get(self, request, entry_id):
        entry = get_object_or_404(
            DiaryEntry.objects.select_related("item", "user").prefetch_related("tags"),
            id=entry_id,
        )
        if not viewer_sees(entry, request.user):
            return Response(status=status.HTTP_404_NOT_FOUND)
        exposure.require_media_type(entry.item.media_type)
        payload = diary_service.diary_payload(entry, request=request, viewer=request.user, include_tv_log=True)
        return Response(with_share(payload, entry, request))

    def patch(self, request, entry_id):
        entry = get_object_or_404(DiaryEntry, id=entry_id, user=request.user)
        exposure.require_media_type(entry.item.media_type)
        serializer = DiaryEntryWriteSerializer(data=request.data, partial=True)
        serializer.is_valid(raise_exception=True)
        ref = serializer.validated_data.get("ref")
        if ref:
            exposure.require_media_type(ref["media_type"])
        entry = diary_service.update_entry(entry, serializer.validated_data)
        tv_write = getattr(entry, "tv_write", None)
        anime_write = getattr(entry, "anime_write", None)
        entry = DiaryEntry.objects.select_related("item", "user").prefetch_related("tags").get(id=entry.id)
        payload = diary_service.diary_payload(entry, request=request, viewer=request.user, include_tv_log=True)
        if tv_write is not None:
            payload.update(diary_service.tv_write_payload(tv_write, serializer.validated_data, created=False))
        if anime_write is not None:
            payload.update(diary_service.anime_write_payload(anime_write, created=False))
        return Response(with_share(payload, entry, request))

    def delete(self, request, entry_id):
        entry = get_object_or_404(DiaryEntry, id=entry_id, user=request.user)
        exposure.require_media_type(entry.item.media_type)
        if tv_tracking.supports(entry.item):
            # TV-406: only the log's own viewing and fills go. With the version the
            # dialog showed, a stale one that would unmark episodes is a 409 (TV-705).
            tracking_service._call_tv(
                tv_tracking.delete_log,
                request.user,
                entry,
                expected_version=tracking_service.int_param(
                    request.query_params.get("expected_version"),
                    "expected_version",
                ),
                mutation_id=request.query_params.get("mutation_id") or None,
                entry_point=tv_tracking.APP,
            )
            return Response(status=status.HTTP_204_NO_CONTENT)
        if anime_tracking.supports(entry.item):
            # AN-400: only the log's own fills go; a stale version that would unmark
            # episodes is a 409, as for TV.
            tracking_service._call_tv(
                anime_tracking.delete_log,
                request.user,
                entry,
                expected_version=tracking_service.int_param(
                    request.query_params.get("expected_version"),
                    "expected_version",
                ),
                mutation_id=request.query_params.get("mutation_id") or None,
                entry_point=anime_tracking.APP,
            )
            return Response(status=status.HTTP_204_NO_CONTENT)
        delete_diary_entry(request.user, entry)
        return Response(status=status.HTTP_204_NO_CONTENT)


class DiaryTagsView(APIView):
    """Tag autocomplete for diary entries."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user if request.query_params.get("mine") == "true" else None
        limit = None if request.query_params.get("all") == "true" else 10
        results = diary_service.tag_results(request.query_params.get("q", ""), user=user, limit=limit)
        if user is not None and request.query_params.get("media") == "true":
            # The Tags page's poster stacks: each tag's newest titles.
            diary_service.add_tag_media(
                results,
                DiaryEntry.objects.filter(user=user),
                request=request,
                viewer=request.user,
            )
        return Response({"results": results})


class DiaryLikeView(APIView):
    """Like/unlike a diary entry."""

    permission_classes = [IsAuthenticated]

    def post(self, request, entry_id):
        return Response(
            set_like(
                request.user,
                target_type=ContentLike.DIARY_ENTRY,
                target_id=entry_id,
                liked=True,
            ),
        )

    def delete(self, request, entry_id):
        return Response(
            set_like(
                request.user,
                target_type=ContentLike.DIARY_ENTRY,
                target_id=entry_id,
                liked=False,
            ),
        )


class DiaryShareView(APIView):
    """Share a log: its lasting link, keeping the card the owner's app drew.

    Anyone who may share the log gets its link; only its owner's ``picture`` is kept,
    so nobody else can change what its link shows.
    """

    permission_classes = [IsAuthenticated]

    def post(self, request, entry_id):
        entries = DiaryEntry.objects.select_related("item", "user")
        entry = get_object_or_404(entries, id=entry_id)
        viewer = request.user
        if not viewer_sees(entry, viewer) or not diary_service.can_share(entry, viewer):
            return Response(status=status.HTTP_404_NOT_FOUND)
        exposure.require_media_type(entry.item.media_type)
        diary_service.prime_show_titles([entry])
        picture = request.FILES.get("picture") if entry.user_id == viewer.id else None
        if picture is not None:
            problem = sharing.check_picture(picture)
            if problem:
                return Response(
                    {"picture": [problem]},
                    status=status.HTTP_400_BAD_REQUEST,
                )
        link = sharing.link_for(entry)
        if picture is not None:
            sharing.save_picture(link, picture)
        return Response(
            {"url": sharing.url(link, request), "title": sharing.preview_title(entry)},
        )


class ShareResolveView(APIView):
    """Say what a share link the app was opened with shows.

    The log or list, when the viewer may see it in the app; else the card the link was
    sent with, when the link opens; else 404 (410 for a deleted one). A title's link
    names the title. A profile's link
    names the profile, which the app opens as it would any profile.
    """

    permission_classes = [IsAuthenticated]

    def get(self, request):
        url = request.query_params.get("url")
        title = sharing.parse_title_url(url)
        if title is not None:
            return self.title(*title)
        parsed = sharing.parse_url(url)
        if parsed is not None and parsed[1] is None:
            return self.profile(request, parsed[0])
        return self.link(request, url)

    @staticmethod
    def link(request, url):
        """Say what a log's or list's link shows the viewer."""
        link, key = sharing.find_by_url(url)
        if link is None or not not_blocked(request.user, link.user):
            return Response({"detail": "not_found"}, status=status.HTTP_404_NOT_FOUND)
        shown = sharing.subject(link)
        if shown is None:
            gone = {"detail": "deleted", "title": link.title}
            return Response(gone, status=status.HTTP_410_GONE)
        if sharing.is_list_link(link):
            can_view = sharing.list_opens_in_app(shown, request.user)
            ref = {"list_id": shown.id}
        else:
            can_view = viewer_sees(shown, request.user)
            ref = {"entry_id": shown.id}
        if can_view:
            return Response({**ref, "can_view": True})
        if not sharing.opens_for(link, key):
            return Response({"detail": "private"}, status=status.HTTP_404_NOT_FOUND)
        return Response(
            {
                **ref,
                "can_view": False,
                "title": link.title,
                "user": user_summary(link.user, request),
                "picture_url": sharing.card_or_poster_url(link, request),
            }
        )

    @staticmethod
    def title(kind, slug):
        """Name the title a link opens, as the media ref the app opens it by."""
        link = sharing.find_title(kind, slug)
        if link is None:
            return Response({"detail": "not_found"}, status=status.HTTP_404_NOT_FOUND)
        item = link.item
        media = {
            "source": item.source,
            "media_type": item.media_type,
            "media_id": item.media_id,
            "season_number": item.season_number,
            "episode_number": item.episode_number,
            "item_id": item.id,
        }
        return Response({"media": media})

    @staticmethod
    def profile(request, username):
        """Name the profile a link opens, unless a block hides it."""
        owner = get_user_model().objects.filter(username=username).first()
        if owner is None or not not_blocked(request.user, owner):
            return Response({"detail": "not_found"}, status=status.HTTP_404_NOT_FOUND)
        return Response({"profile": owner.username})


def not_blocked(viewer, owner):
    """Return whether a link may show anything: a block hides it, as the profile."""
    return viewer.id == owner.id or not users_blocked(viewer, owner)
