"""Curated artwork: a curator's artwork pick is everyone's default until they pick their own.

Curators are admins and artwork curators. An admin's pick always beats an artwork
curator's, whichever came first.
"""

from django.db.models import Prefetch, Q, prefetch_related_objects

from app.models import BookEditionPreference, CustomBackdropPreference, CustomPosterPreference, MediaTypes, Sources

# Item relation and attribute that hold prefetched curator picks, per kind of artwork.
_PREFETCHED = {
    CustomPosterPreference: ("customposterpreference_set", "curated_poster_preferences"),
    CustomBackdropPreference: ("custombackdroppreference_set", "curated_backdrop_preferences"),
}


def music_picks_apply(item):
    """Return whether saved artwork picks apply to an Item: all but Apple Music albums.

    An Apple Music album always shows Apple's cover. Picks made while it was a
    MusicBrainz album stay saved, and apply again if it goes back to MusicBrainz.
    """
    return item is None or not (
        item.source == Sources.APPLE_MUSIC.value and item.media_type == MediaTypes.MUSIC.value
    )


_CURATORS = Q(user__is_staff=True) | Q(user__is_artwork_curator=True)


def _picked_by_curators(model):
    """Match a curator's picks; the cover of a copy they own isn't one (BE-004)."""
    if model is CustomPosterPreference:
        return _CURATORS & (Q(from_edition=False) | ~Q(pick_behind_edition=""))
    return _CURATORS


def _curated_url(preference):
    """Return the artwork a curator picked, behind the cover of a copy they own."""
    return getattr(preference, "pick_behind_edition", "") or preference.custom_image_url


# Admin picks first, then artwork curators' picks; newest first within each.
_CURATED_ORDER = ("-user__is_staff", "-updated_at")


def curated_preferences(model):
    """Curator picks of one kind of artwork, the winning pick first."""
    return model.objects.filter(_picked_by_curators(model)).order_by(*_CURATED_ORDER)


def curated_prefetches(prefix=""):
    """Prefetch curator poster and backdrop picks, through ``prefix`` (e.g. ``item__``)."""
    return [
        Prefetch(f"{prefix}{lookup}", queryset=curated_preferences(model), to_attr=to_attr)
        for model, (lookup, to_attr) in _PREFETCHED.items()
    ]


def prime_curated_artwork(items):
    """Load curator poster and backdrop picks for a page of Items in two queries."""
    items = [item for item in items if item is not None]
    if items:
        prefetch_related_objects(items, *curated_prefetches())


def curated_image_url(model, item):
    """Return the winning curator pick of this kind for an Item, or None."""
    if item is None or item.pk is None or not music_picks_apply(item):
        return None
    to_attr = _PREFETCHED.get(model, (None, None))[1]
    prefetched = getattr(item, to_attr, None) if to_attr else None
    if prefetched is None:
        preference = curated_preferences(model).filter(item=item).first()
    else:
        preference = prefetched[0] if prefetched else None
    return _curated_url(preference) if preference else None


def picked_image_urls(items, model, user):
    """Map Item ids to the pick each viewer sees: their own, else a curator's."""
    item_ids = [item.pk for item in items if music_picks_apply(item)]
    if not item_ids:
        return {}
    viewer_id = user.pk if user is not None and user.is_authenticated else None
    owners = _picked_by_curators(model)
    if viewer_id:
        owners |= Q(user_id=viewer_id)
    own, curated = {}, {}
    for preference in model.objects.filter(owners, item_id__in=item_ids).order_by(*_CURATED_ORDER):
        if preference.user_id == viewer_id:
            own[preference.item_id] = preference.custom_image_url
        else:
            curated.setdefault(preference.item_id, _curated_url(preference))
    return {**curated, **own}


def edition_cover(user, item):
    """Return the cover of the copy of a book this reader holds, or "" (BE-004)."""
    held = BookEditionPreference.objects.filter(user=user, item=item).first()
    return held.shown_cover if held else ""


def pick_poster(user, item, url, accent):
    """Save a reader's poster. Picking their edition's own cover goes back to following it."""
    from_edition = url == edition_cover(user, item)
    CustomPosterPreference.objects.update_or_create(
        user=user,
        item=item,
        defaults={
            "custom_image_url": url,
            "accent_color": accent,
            "from_edition": from_edition,
            "pick_behind_edition": "",
        },
    )
    # Only an admin's pick becomes the title's own cover, and an edition's cover is never
    # one; an artwork curator's still shows for everyone through the curated picks.
    if user.is_staff and not from_edition:
        item.image = url
        item.poster_accent_color = accent
        item.save(update_fields=["image", "poster_accent_color"])
