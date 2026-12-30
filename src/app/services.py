"""Services for diary and media consumption functionality."""
import logging
from django.utils import timezone
from django.db import transaction

from api.services import stats_cache
from app import user_calendar
from app.models import DiaryEntry, Item, Media, MediaLike, MediaTypes, Status
from app.tasks import update_daily_statistics

logger = logging.getLogger(__name__)


COMPLETABLE_MEDIA_MODELS = {
    MediaTypes.MOVIE.value: "Movie",
    MediaTypes.GAME.value: "Game",
    MediaTypes.ANIME.value: "Anime",
    MediaTypes.MANGA.value: "Manga",
    MediaTypes.COMIC.value: "Comic",
    MediaTypes.BOOK.value: "Book",
    MediaTypes.MUSIC.value: "Music",
}


def _media_model(media_type):
    model_name = COMPLETABLE_MEDIA_MODELS.get(media_type)
    if not model_name:
        return None
    from django.apps import apps

    return apps.get_model("app", model_name)


def _add_tags_to_entry(entry, tag_names):
    """Add tags to a diary entry."""
    from app.models import Tag, DiaryEntryTag
    
    for tag_name in tag_names:
        tag_name = tag_name.strip().lower()
        if not tag_name:
            continue
            
        # Get or create the tag
        tag, created = Tag.objects.get_or_create(name=tag_name)
        
        # Create the relationship if it doesn't exist
        DiaryEntryTag.objects.get_or_create(
            diary_entry=entry,
            tag=tag
        )


def update_diary_entry_tags(entry, tag_names):
    """Update tags for a diary entry."""
    # Clear existing tags
    entry.tags.clear()
    
    # Add new tags
    if tag_names:
        _add_tags_to_entry(entry, tag_names)


def set_media_like(user, item: Item, liked: bool, *, audit=True, sync_diary=True):
    """Set the canonical user/title like."""
    from app import anime_tracking, book_tracking, game_tracking, series_tracking, single_weight, tv_tracking

    if tv_tracking.supports(item):
        # TV-303 to TV-305: a heart can mark an unstarted show, season or episode watched;
        # it never copies onto logs (SW-202).
        tv_tracking.set_like(user, item, liked, entry_point=tv_tracking.WEB)
        return MediaLike.objects.filter(user=user, item=item).first()

    if anime_tracking.supports(item):
        # AN-301: a heart marks a title not started, and is refused partway.
        anime_tracking.set_like(user, item, liked, entry_point=anime_tracking.WEB)
        return MediaLike.objects.filter(user=user, item=item).first()

    if game_tracking.supports(item):
        return game_tracking.set_like(user, item, liked, audit=audit)

    if book_tracking.supports(item):
        return book_tracking.set_like(user, item, liked)

    if series_tracking.supports(item):
        return series_tracking.set_like(user, item, liked)

    if single_weight.supports(item):
        return single_weight.set_like(user, item, liked, audit=audit)

    if liked:
        media_like, created = MediaLike.objects.get_or_create(user=user, item=item)
        action = "media_like"
    else:
        deleted, _ = MediaLike.objects.filter(user=user, item=item).delete()
        media_like = None
        created = bool(deleted)
        action = "media_unlike"

    if sync_diary:
        DiaryEntry.objects.filter(user=user, item=item).exclude(liked=liked).update(liked=liked)
        stats_cache.bump_user(user)

    if audit and created:
        from social.models import SocialAuditLog

        SocialAuditLog.objects.create(
            actor=user,
            action=action,
            target_type="item",
            target_id=item.id,
        )
    return media_like


def create_diary_entry(
    user,
    item: Item,
    *,
    consumed_at=None,
    rating=None,
    review="",
    liked=False,
    is_rewatch=False,
    auto_mark_consumed=False,
    tags=None,
    review_title="",
    contains_spoilers=False,
    visibility="public",
    import_source="",
    import_source_id="",
    import_source_order=None,
    emit_activity=True,
    update_current=True,
    mutation_id=None,
    force_direct=False,
    **game_fields,
) -> DiaryEntry:
    """
    Create a diary entry for a media item.
    
    Args:
        user: The user creating the entry
        item: The Item being logged
        consumed_at: When the item was consumed (defaults to now)
        rating: Optional rating (0-10)
        review: Optional review text
        liked: Whether the user liked the item
        is_rewatch: Whether this is a rewatch
        auto_mark_consumed: Whether to also mark the media as consumed
        tags: List of tag names to attach to the entry
        force_direct: For a book, a read of its own, as an import's date is
    
    Returns:
        The created DiaryEntry instance
    """
    from uuid import uuid4

    from app import anime_tracking, book_tracking, game_tracking, series_tracking, single_weight, tv_tracking

    if anime_tracking.supports(item):
        # AN-400: every log means finished; auto_mark_consumed is ignored. An import's
        # log dates the fills of its mark (AN-800).
        return anime_tracking.create_log(
            user,
            item,
            consumed_at=consumed_at,
            rating=rating,
            review=review,
            liked=liked,
            is_rewatch=is_rewatch,
            tags=tags,
            review_title=review_title,
            contains_spoilers=contains_spoilers,
            visibility=visibility,
            emit_activity=emit_activity,
            update_current=update_current,
            import_source=import_source,
            import_source_id=import_source_id,
            import_source_order=import_source_order,
            entry_point=anime_tracking.IMPORT if import_source else anime_tracking.WEB,
            mutation_id=mutation_id,
        ).entry

    if tv_tracking.supports(item):
        # TV-400 to TV-407: the log puts the show in the library, counts its target
        # watched (auto_mark_consumed is ignored) and posts one diary activity (TV-703).
        return tv_tracking.create_log(
            user,
            item,
            consumed_at=consumed_at,
            rating=rating,
            review=review,
            liked=liked,
            is_rewatch=is_rewatch,
            tags=tags,
            review_title=review_title,
            contains_spoilers=contains_spoilers,
            visibility=visibility,
            emit_activity=emit_activity,
            entry_point=tv_tracking.WEB,
            mutation_id=mutation_id,
        ).entry

    if game_tracking.supports(item):
        _, entry = game_tracking.complete(
            user, item, completion_date=consumed_at,
            rating=rating, review=review, liked=liked, is_rewatch=is_rewatch,
            tags=tags, review_title=review_title, contains_spoilers=contains_spoilers,
            mutation_id=mutation_id, import_source=import_source,
            import_source_id=import_source_id, import_source_order=import_source_order,
            emit_activity=emit_activity, update_current=update_current, **game_fields,
        )
        return entry

    if book_tracking.supports(item):
        _, entry = book_tracking.complete(
            user,
            item,
            completion_date=consumed_at or user_calendar.today(user),
            rating=rating,
            review=review,
            liked=liked,
            is_rewatch=is_rewatch,
            tags=tags,
            review_title=review_title,
            contains_spoilers=contains_spoilers,
            mutation_id=mutation_id or uuid4(),
            import_source=import_source,
            import_source_id=import_source_id,
            import_source_order=import_source_order,
            emit_activity=emit_activity,
            update_current=update_current,
            force_direct=force_direct,
        )
        return entry

    if series_tracking.supports(item):
        # A log always means finished, whatever auto_mark_consumed says (MC-103, MC-500).
        _, entry = series_tracking.complete(
            user,
            item,
            completion_date=consumed_at or user_calendar.today(user),
            rating=rating,
            review=review,
            liked=liked,
            is_rewatch=is_rewatch,
            tags=tags,
            review_title=review_title,
            contains_spoilers=contains_spoilers,
            visibility=visibility,
            mutation_id=mutation_id,
            import_source=import_source,
            import_source_id=import_source_id,
            import_source_order=import_source_order,
            emit_activity=emit_activity,
            update_current=update_current,
        )
        return entry

    if single_weight.supports(item):
        entry, _ = single_weight.create_log(
            user,
            item,
            consumed_at=consumed_at,
            rating=rating,
            review=review,
            liked=liked,
            is_rewatch=is_rewatch,
            tags=tags,
            review_title=review_title,
            contains_spoilers=contains_spoilers,
            import_source=import_source,
            import_source_id=import_source_id,
            import_source_order=import_source_order,
            emit_activity=emit_activity,
        )
        return entry

    if consumed_at is None:
        consumed_at = timezone.now()
    
    if tags is None:
        tags = []

    with transaction.atomic():
        # Get progress snapshot for games
        progress_snapshot = None
        if item.media_type == 'game':
            from app.models import Game
            game_instance = Game.objects.filter(user=user, item=item).first()
            if game_instance:
                # Store playtime in minutes in progress_snapshot
                progress_snapshot = {
                    "playtime_minutes": game_instance.progress,
                    "formatted_playtime": game_instance.formatted_progress,
                }
        
        title_liked = liked or MediaLike.objects.filter(user=user, item=item).exists()

        # Create the diary entry
        entry = DiaryEntry.objects.create(
            user=user,
            item=item,
            consumed_at=consumed_at,
            rating=rating,
            review=review,
            liked=title_liked,
            is_rewatch=is_rewatch,
            progress_snapshot=progress_snapshot,
            review_title=review_title,
            contains_spoilers=contains_spoilers,
            visibility=visibility,
            import_source=import_source,
            import_source_id=import_source_id,
            import_source_order=import_source_order,
        )

        if liked:
            set_media_like(user, item, True)
        
        # Add tags to the entry
        if tags:
            _add_tags_to_entry(entry, tags)
        
        # Optionally mark as consumed
        if auto_mark_consumed:
            model = _media_model(item.media_type)
            if model:
                media_instance, created = model.objects.get_or_create(
                    item=item,
                    user=user,
                    defaults={
                        "status": Status.COMPLETED.value,
                        "end_date": consumed_at,
                    }
                )
                if not created:
                    media_instance.mark_consumed()
                    media_instance.end_date = consumed_at
                    media_instance.save(update_fields=["end_date"])

        # Queue statistics update
        transaction.on_commit(lambda: update_daily_statistics.delay(
            user_id=user.id,
            date_str=consumed_at.isoformat(),
        ))
        
    logger.info(
        "Created diary entry for %s by %s (auto_mark_consumed=%s, tags=%s)",
        item,
        user,
        auto_mark_consumed,
        tags,
    )
    return entry


def sync_tracking_from_diary_entry(entry, *, previous_consumed_at=None):
    """Sync completed tracking dates from a diary entry date edit."""
    from app import anime_tracking, book_tracking, game_tracking, series_tracking, single_weight, tv_tracking

    if tv_tracking.supports(entry.item) or anime_tracking.supports(entry.item):
        # TV-405: a log's date moves only its own viewing, in tv_tracking.update_log.
        return

    if (
        game_tracking.supports(entry.item)
        or book_tracking.supports(entry.item)
        or series_tracking.supports(entry.item)
    ):
        return

    if single_weight.supports(entry.item):
        return

    if previous_consumed_at == entry.consumed_at:
        return

    model = _media_model(entry.item.media_type)
    if model:
        media_instance = model.objects.filter(user=entry.user, item=entry.item).first()
        if media_instance and (
            media_instance.status == Status.COMPLETED.value
            or (
                entry.item.media_type == MediaTypes.BOOK.value
                and media_instance.completion_diary_entry_id == entry.id
            )
        ):
            media_instance.end_date = entry.consumed_at
            media_instance.save(update_fields=["end_date"])

    transaction.on_commit(lambda: update_daily_statistics.delay(
        user_id=entry.user_id,
        date_str=entry.consumed_at.isoformat(),
    ))


def update_diary_entry(entry, data, *, tags=None):
    """Update a diary entry and keep title-level state in sync."""
    from app import anime_tracking, book_tracking, game_tracking, series_tracking, single_weight, tv_tracking

    if tv_tracking.supports(entry.item):
        # TV-405, TV-407, TV-501, TV-502.
        result = tv_tracking.update_log(entry, data, tags=tags, entry_point=tv_tracking.WEB)
        return result.entry or entry

    if anime_tracking.supports(entry.item):
        result = anime_tracking.update_log(entry, data, tags=tags, entry_point=anime_tracking.WEB)
        return result.entry or entry

    if game_tracking.supports(entry.item):
        if tags is None:
            return game_tracking.update_completion(entry, data)
        return game_tracking.update_completion(entry, data, tags=tags)

    if book_tracking.supports(entry.item):
        if tags is None:
            return book_tracking.update_completion(entry, data)
        return book_tracking.update_completion(entry, data, tags=tags)

    if series_tracking.supports(entry.item):
        if tags is None:
            return series_tracking.update_completion(entry, data)
        return series_tracking.update_completion(entry, data, tags=tags)

    if single_weight.supports(entry.item):
        return single_weight.update_log(entry, data, tags=tags)

    from social.models import Activity, SocialAuditLog

    previous_consumed_at = entry.consumed_at
    snapshot = {}
    with transaction.atomic():
        for field in [
            "consumed_at",
            "rating",
            "review",
            "review_title",
            "liked",
            "is_rewatch",
            "contains_spoilers",
            "visibility",
        ]:
            if field not in data:
                continue
            old_value = getattr(entry, field)
            new_value = data[field]
            setattr(entry, field, new_value)
            if old_value != new_value and field in {"rating", "consumed_at"}:
                if field == "consumed_at":
                    snapshot[field] = new_value.isoformat()
                else:
                    snapshot[field] = str(new_value) if new_value is not None else None
        entry.save()
        if "consumed_at" in data:
            sync_tracking_from_diary_entry(entry, previous_consumed_at=previous_consumed_at)
        if "liked" in data:
            set_media_like(entry.user, entry.item, data["liked"])
        if tags is not None:
            update_diary_entry_tags(entry, tags)
        Activity.objects.filter(
            actor=entry.user,
            verb="diary_created",
            target_type="diary",
            target_id=entry.id,
        ).update(
            visibility=entry.visibility,
            snapshot={
                "rating": str(entry.rating) if entry.rating is not None else None,
                "liked": bool(entry.liked),
            },
        )
        SocialAuditLog.objects.create(
            actor=entry.user,
            action="diary_updated",
            target_type="diary",
            target_id=entry.id,
            metadata=snapshot,
        )
    return entry


def delete_diary_entry(user, entry):
    """Delete a diary entry and mirror web tracking side effects."""
    from app import anime_tracking, book_tracking, game_tracking, series_tracking, single_weight, tv_tracking

    if tv_tracking.supports(entry.item):
        # TV-406: only the log's own viewing and fills go; TV-208 then applies.
        return tv_tracking.delete_log(user, entry, entry_point=tv_tracking.WEB)

    if anime_tracking.supports(entry.item):
        # AN-400: only the log's own fills go; TV-208 then applies.
        return anime_tracking.delete_log(user, entry, entry_point=anime_tracking.WEB)

    if game_tracking.supports(entry.item):
        return game_tracking.delete_completion(user, entry)

    if book_tracking.supports(entry.item):
        return book_tracking.delete_completion(user, entry)

    if series_tracking.supports(entry.item):
        return series_tracking.delete_completion(user, entry)

    if single_weight.supports(entry.item):
        return single_weight.delete_log(user, entry)

    from social.models import Activity, SocialAuditLog
    from app.models import Book, Movie

    item = entry.item
    book_instance = None
    book_completion_entry = False
    if item.media_type == MediaTypes.BOOK.value:
        book_instance = Book.objects.filter(user=user, item=item).first()
        book_completion_entry = bool(
            book_instance and book_instance.completion_diary_entry_id == entry.id
        )

    snapshot = {
        "rating": str(entry.rating) if entry.rating is not None else None,
        "consumed_at": entry.consumed_at.isoformat(),
    }
    with transaction.atomic():
        Activity.objects.filter(
            actor=user,
            target_type="diary",
            target_id=entry.id,
        ).delete()
        SocialAuditLog.objects.create(
            actor=user,
            action="diary_deleted",
            target_type="diary",
            target_id=entry.id,
            metadata=snapshot,
        )
        entry.delete()

        remaining_entries = DiaryEntry.objects.filter(user=user, item=item).exists()
        if not remaining_entries:
            if item.media_type == MediaTypes.MOVIE.value:
                Movie.objects.filter(user=user, item=item).delete()
            elif item.media_type == MediaTypes.BOOK.value and book_instance and not book_instance.completed_manually:
                book_instance.delete()
        elif item.media_type == MediaTypes.BOOK.value and book_instance and book_completion_entry:
            book_instance.completion_diary_entry = None
            book_instance.save(update_fields=["completion_diary_entry"])


def mark_consumed(user, media_instance: Media, when=None):
    """
    Mark a media item as consumed without creating a diary entry.
    
    Args:
        user: The user marking the item
        media_instance: The Media instance to mark
        when: Optional datetime for when it was consumed (defaults to now)
    """
    from app import anime_tracking, book_tracking, game_tracking, series_tracking, single_weight, tv_listing, tv_tracking

    if anime_tracking.supports(media_instance.item):
        # AN-300: every aired episode watched, undated, as one mark.
        result = anime_tracking.mark_watched(user, media_instance.item, entry_point=anime_tracking.WEB)
        media_instance.refresh_from_db()
        return result

    if tv_tracking.supports(media_instance.item):
        # TV-300: every aired episode under the eye watched, undated, as one mark.
        item = media_instance.item
        result = tv_tracking.mark_watched(
            user,
            tv_listing.show_item_for(item),
            season_number=item.season_number if item.media_type == MediaTypes.SEASON.value else None,
            entry_point=tv_tracking.WEB,
        )
        media_instance.refresh_from_db()
        return result

    if game_tracking.supports(media_instance.item):
        return game_tracking.mark_completed(user, media_instance.item)

    if book_tracking.supports(media_instance.item):
        return book_tracking.mark_read(user, media_instance.item)

    if series_tracking.supports(media_instance.item):
        return series_tracking.mark_read(user, media_instance.item)

    if single_weight.supports(media_instance.item):
        return single_weight.mark_consumed(user, media_instance.item)

    if when is None:
        when = timezone.now()
        
    with transaction.atomic():
        # Set the end date explicitly before marking consumed
        media_instance.end_date = when
        media_instance.mark_consumed()
        
        # Queue statistics update
        transaction.on_commit(lambda: update_daily_statistics.delay(
            user_id=user.id,
            date_str=when.isoformat(),
        ))
    
    logger.info("Marked %s as consumed by %s", media_instance, user)
