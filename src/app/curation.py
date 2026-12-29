"""Curated artwork: a curator's artwork pick is everyone's default until they pick their own.

Curators are admins and artwork curators. An admin's pick always beats an artwork
curator's, whichever came first.
"""

from django.db.models import Prefetch, Q, prefetch_related_objects

from app.models import CustomBackdropPreference, CustomPosterPreference, MediaTypes, Sources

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
    return _CURATORS & Q(from_edition=False) if model is CustomPosterPreference else _CURATORS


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
    return preference.custom_image_url if preference else None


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
        picks = own if preference.user_id == viewer_id else curated
        picks.setdefault(preference.item_id, preference.custom_image_url)
    return {**curated, **own}
