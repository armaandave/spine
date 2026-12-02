"""Share links: a log's address, who may open it, and the card it shows.

A log shared from the app gets one lasting address, /@<user>/<kind>/<slug>
("/@armaan/film/dune-part-two"). Anyone may open it while the log is public on a
public account; any other log's link carries its `key` (?s=...), so only the people
it was sent to can open it. The app draws the link card and sends it with every share
and after every edit; a card drawn before the log last changed isn't shown, and the
poster stands in until a new one comes.

A user's list shares the same way, at /@<user>/list/<slug>. A title, a page of its own
that isn't anybody's, is /<kind>/<slug> ("/film/dune-part-two"): always public, and any
sharer's card is kept.
"""

import hashlib
import secrets
from urllib.parse import parse_qs, quote, unquote, urlsplit

from django.conf import settings
from django.db import IntegrityError, models, transaction
from django.utils import timezone
from django.utils.text import slugify
from PIL import Image, UnidentifiedImageError

from api.permissions import can_view_user_profile, users_blocked
from api.serializers.common import image_url, media_summary_from_item
from app import exposure, single_weight
from app.models import Item, MediaTypes
from social.models import ProfileShare, ShareLink, TitleShare
from users import hall_of_fame

# The word for each type in an address; any other type is its own word.
KINDS = {
    "movie": "film",
    "tv": "show",
    "season": "show",
    "episode": "show",
    "music": "album",
}
# What a title's address starts with, for each type; a title link has no username.
TITLE_KINDS = (
    "film",
    "show",
    "album",
    "anime",
    "manga",
    "book",
    "comic",
    "game",
    "boardgame",
)
LIST_KIND = "list"
MAX_PICTURE_BYTES = 5 * 1024 * 1024
PICTURE_FORMAT = "JPEG"
ADDRESS_SEGMENTS = 3
MAX_ADDRESS_TRIES = 50
TITLE_SEGMENTS = 2


def is_public(entry):
    """Return whether anyone may see the log.

    A public log (a half-star log always is) on a public account.
    """
    item_public = single_weight.uses_half_star_rating(entry.item)
    public_log = item_public or entry.visibility == "public"
    return public_log and not entry.user.profile_private


def _show_title(entry):
    if not hasattr(entry, "tv_show_title"):
        # The diary service imports this module, so it's loaded here.
        from api.services.diary import prime_show_titles

        prime_show_titles([entry])
    return entry.tv_show_title or entry.item.title


def display_title(entry):
    """Return the title as the log's page names it: a season or episode by its show."""
    item = entry.item
    if item.media_type == "season" and item.season_number is not None:
        return f"{_show_title(entry)}, Season {item.season_number}"
    if (
        item.media_type == "episode"
        and item.season_number is not None
        and item.episode_number is not None
    ):
        return f"{_show_title(entry)}, S{item.season_number} E{item.episode_number}"
    return item.title


def preview_title(entry):
    """Return a link preview's title: "Dune · armaan's review" ("log" without words)."""
    word = "review" if (entry.review or "").strip() else "log"
    return f"{display_title(entry)} · {entry.user.username}'s {word}"


def _base_slug(entry):
    item = entry.item
    show = slugify(_show_title(entry))
    if item.media_type == "season" and item.season_number is not None:
        slug = f"{show}-season-{item.season_number}"
    elif (
        item.media_type == "episode"
        and item.season_number is not None
        and item.episode_number is not None
    ):
        slug = f"{show}-s{item.season_number}e{item.episode_number}"
    else:
        slug = slugify(item.title)
    return slug.strip("-")[:100].strip("-") or "log"


def link_for(entry):
    """Return the log's link, made the first time it's shared.

    A second log of the same title gets "-2".
    """
    existing = ShareLink.objects.filter(entry=entry).first()
    if existing is not None:
        return existing
    kind = KINDS.get(entry.item.media_type, entry.item.media_type)
    base = _base_slug(entry)
    for attempt in range(1, MAX_ADDRESS_TRIES):
        slug = base if attempt == 1 else f"{base}-{attempt}"
        taken = ShareLink.objects.filter(user=entry.user, kind=kind, slug=slug)
        if taken.exists():
            continue
        try:
            with transaction.atomic():
                return ShareLink.objects.create(
                    entry=entry,
                    user=entry.user,
                    kind=kind,
                    slug=slug,
                    key=secrets.token_urlsafe(9),
                    title=display_title(entry),
                )
        except IntegrityError:
            # Someone shared it (or took the address) at the same moment.
            existing = ShareLink.objects.filter(entry=entry).first()
            if existing is not None:
                return existing
    msg = f"No free share address for diary entry {entry.pk}"
    raise RuntimeError(msg)


def find(username, kind, slug):
    """Return the link at /@username/kind/slug, or None."""
    return (
        ShareLink.objects.select_related("user", "entry__item", "entry__user", "custom_list")
        .filter(user__username=username, kind=kind, slug=slug)
        .first()
    )


def parse_url(url):
    """Return the parts of a share address, or None for anything else.

    (username, kind, slug, key) for a log's or list's; (username, None, None, key) for
    a profile's. A title's address has no username: see `parse_title_url`.
    """
    parts = urlsplit(url or "")
    segments = [unquote(segment) for segment in parts.path.split("/") if segment]
    if len(segments) not in (1, ADDRESS_SEGMENTS) or not segments[0].startswith("@"):
        return None
    username = segments[0][1:]
    if not username:
        return None
    key = (parse_qs(parts.query).get("s") or [""])[0]
    if len(segments) == 1:
        return username, None, None, key
    return username, segments[1], segments[2], key


def find_by_url(url):
    """Return the log link an address names and its key: (link or None, key)."""
    parsed = parse_url(url)
    if parsed is None or parsed[1] is None:
        return None, ""
    username, kind, slug, key = parsed
    return find(username, kind, slug), key


def is_list_link(link):
    """Return whether the link is a list's, not a log's."""
    return link.kind == LIST_KIND


def subject(link):
    """Return what the link shows, a log or a list; None once it's deleted."""
    return link.custom_list if is_list_link(link) else link.entry


def link_is_public(link):
    """Return whether anyone may open the link without its key."""
    shown = subject(link)
    if shown is None:
        return False
    return list_is_public(shown) if is_list_link(link) else is_public(shown)


def opens_for(link, key):
    """Return whether the link shows what it names: to anyone if public, else by key."""
    if subject(link) is None:
        return False
    if link_is_public(link):
        return True
    return bool(key) and secrets.compare_digest(str(key), link.key)


def has_fresh_picture(link):
    """Return whether the link card was drawn from the log or list as it is now."""
    shown = subject(link)
    return bool(
        link.picture
        and shown is not None
        and link.picture_drawn_for
        and link.picture_drawn_for >= shown.updated_at,
    )


def save_picture(link, upload):
    """Keep the card the app drew in place of the last one, removed once it's saved."""
    old = link.picture.name if link.picture else ""
    link.picture.save(f"{secrets.token_hex(16)}.jpg", upload, save=False)
    link.picture_drawn_for = subject(link).updated_at
    link.title = link.custom_list.name if is_list_link(link) else display_title(link.entry)
    link.save(update_fields=["picture", "picture_drawn_for", "title"])
    if old:
        link.picture.storage.delete(old)


def base_url(request):
    """Return where links point.

    SHARE_BASE_URL once Spine has its own domain, else the address this request came
    to (api.spine-api.com in production).
    """
    configured = (settings.SHARE_BASE_URL or "").rstrip("/")
    return configured or request.build_absolute_uri("/").rstrip("/")


def path(link):
    """Return the link's path: /@armaan/film/dune-part-two."""
    return f"/@{quote(link.user.username)}/{link.kind}/{link.slug}"


def _key_query(link):
    if link_is_public(link):
        return ""
    return f"s={link.key}"


def url(link, request):
    """Return the link to send: its key too unless the log is public."""
    query = _key_query(link)
    return f"{base_url(request)}{path(link)}" + (f"?{query}" if query else "")


def picture_url(link, request):
    """Return the card's address, new with every card so no preview shows an old one."""
    stamp = int(link.picture_drawn_for.timestamp()) if link.picture_drawn_for else 0
    query = "&".join(part for part in (_key_query(link), f"v={stamp}") if part)
    return f"{base_url(request)}{path(link)}/card.jpg?{query}"


def card_or_poster_url(link, request):
    """Return the link card when it shows the log as it is, else the title's poster."""
    if has_fresh_picture(link):
        return picture_url(link, request)
    item = _list_cover_item(link.custom_list) if is_list_link(link) else link.entry.item
    return poster_url_for(item, request)


def poster_url_for(item, request):
    """Return the title's poster as everyone sees it (curated artwork first)."""
    if item is None:
        return image_url(request, None)
    summary = media_summary_from_item(
        item,
        request=request,
        user=None,
        include_user_state=False,
    )
    return summary.get("poster_url") or summary.get("image_url") or image_url(request, None)


def _list_cover_item(custom_list):
    """Return the list's first title, as its page orders them."""
    first = (
        custom_list.customlistitem_set.select_related("item")
        .filter(item__media_type__in=exposure.media_types())
        .order_by(models.F("position").asc(nulls_last=True), "date_added")
        .first()
    )
    return first.item if first else None


def check_picture(upload):
    """Return why the server won't keep a card, else None: it must really be a JPEG."""
    if upload.size > MAX_PICTURE_BYTES:
        return "The picture must be 5 MB or smaller."
    try:
        with Image.open(upload) as image:
            image_format = image.format
    except (UnidentifiedImageError, OSError):
        image_format = None
    finally:
        upload.seek(0)
    if image_format != PICTURE_FORMAT:
        return "Upload a JPEG image."
    return None


# Lists: /@<user>/list/<slug>. The owner shares any of theirs; anyone else only a public
# list on a public account. Its link carries the key unless it is that.


def list_is_public(custom_list):
    """Return whether anyone may see the list: public, on a public account."""
    return (
        custom_list.visibility == "public" and profile_is_public(custom_list.owner)
    )


def can_share_list(custom_list, viewer):
    """Return whether the viewer gets a share button on the list."""
    if viewer is not None and viewer.is_authenticated and custom_list.owner_id == viewer.id:
        return True
    return list_is_public(custom_list) and not users_blocked(viewer, custom_list.owner)


def list_preview_title(custom_list):
    """Return a list link preview's title: "Best of 2025 · armaan's list"."""
    return f"{custom_list.name} · {custom_list.owner.username}'s list"


def list_link_for(custom_list):
    """Return the list's link, made the first time it's shared.

    Its address comes from the name then and stays when the list is renamed. A second
    list of the same name gets "-2".
    """
    existing = ShareLink.objects.filter(custom_list=custom_list).first()
    if existing is not None:
        if existing.title != custom_list.name:
            existing.title = custom_list.name
            existing.save(update_fields=["title"])
        return existing
    base = slugify(custom_list.name).strip("-")[:100].strip("-") or "list"
    for attempt in range(1, MAX_ADDRESS_TRIES):
        slug = base if attempt == 1 else f"{base}-{attempt}"
        taken = ShareLink.objects.filter(user=custom_list.owner, kind=LIST_KIND, slug=slug)
        if taken.exists():
            continue
        try:
            with transaction.atomic():
                return ShareLink.objects.create(
                    custom_list=custom_list,
                    user=custom_list.owner,
                    kind=LIST_KIND,
                    slug=slug,
                    key=secrets.token_urlsafe(9),
                    title=custom_list.name,
                )
        except IntegrityError:
            existing = ShareLink.objects.filter(custom_list=custom_list).first()
            if existing is not None:
                return existing
    msg = f"No free share address for list {custom_list.pk}"
    raise RuntimeError(msg)


def list_opens_in_app(custom_list, viewer):
    """Return whether the viewer may open the list in the app, not only see its card."""
    owner = custom_list.owner
    if users_blocked(viewer, owner):
        return False
    if owner.id == viewer.id or custom_list.collaborators.filter(pk=viewer.pk).exists():
        return True
    if custom_list.visibility == "private":
        return False
    return can_view_user_profile(viewer, owner)


# Titles: /<kind>/<slug>. Anyone shares any title; its link is always public.


def _title_show(item):
    """Return the show's name for a season or episode: its show's Item, else its own."""
    show = Item.objects.filter(
        source=item.source,
        media_id=item.media_id,
        media_type=MediaTypes.TV.value,
    ).first()
    return show.title if show else item.title


def title_display(item):
    """Return the title as its page names it: a season or episode by its show."""
    if item.media_type == MediaTypes.SEASON.value and item.season_number is not None:
        return f"{_title_show(item)}, Season {item.season_number}"
    if (
        item.media_type == MediaTypes.EPISODE.value
        and item.season_number is not None
        and item.episode_number is not None
    ):
        return f"{_title_show(item)}, S{item.season_number} E{item.episode_number}"
    return item.shown_title


def title_preview_title(item):
    """Return a title link preview's title: "Dune on Spine"."""
    return f"{title_display(item)} on Spine"


def _title_slugs(item):
    """Yield the addresses a title may take, best first."""
    if item.media_type == MediaTypes.SEASON.value and item.season_number is not None:
        base = f"{slugify(_title_show(item))}-season-{item.season_number}"
    elif (
        item.media_type == MediaTypes.EPISODE.value
        and item.season_number is not None
        and item.episode_number is not None
    ):
        base = f"{slugify(_title_show(item))}-s{item.season_number}e{item.episode_number}"
    else:
        base = slugify(item.shown_title)
    base = base.strip("-")[:100].strip("-") or "title"
    yield base
    if item.release_year and item.media_type not in (
        MediaTypes.SEASON.value,
        MediaTypes.EPISODE.value,
    ):
        yield f"{base}-{item.release_year}"
    for attempt in range(2, MAX_ADDRESS_TRIES):
        yield f"{base}-{attempt}"


def title_link_for(item):
    """Return the title's link, made the first time it's shared.

    A different title of the same name takes its year ("dune-2021"), then "-2".
    """
    existing = TitleShare.objects.filter(item=item).first()
    if existing is not None:
        return existing
    kind = KINDS.get(item.media_type, item.media_type)
    for slug in _title_slugs(item):
        if TitleShare.objects.filter(kind=kind, slug=slug).exists():
            continue
        try:
            with transaction.atomic():
                return TitleShare.objects.create(item=item, kind=kind, slug=slug)
        except IntegrityError:
            existing = TitleShare.objects.filter(item=item).first()
            if existing is not None:
                return existing
    msg = f"No free share address for item {item.pk}"
    raise RuntimeError(msg)


def find_title(kind, slug):
    """Return the title link at /kind/slug, or None."""
    return TitleShare.objects.select_related("item").filter(kind=kind, slug=slug).first()


def parse_title_url(url):
    """Return (kind, slug) for a title's address, or None for anything else."""
    segments = [unquote(part) for part in urlsplit(url or "").path.split("/") if part]
    if len(segments) == TITLE_SEGMENTS and segments[0] in TITLE_KINDS:
        return segments[0], segments[1]
    return None


def title_path(link):
    """Return the title link's path: /film/dune-part-two."""
    return f"/{link.kind}/{link.slug}"


def title_url(link, request):
    """Return the title link to send."""
    return f"{base_url(request)}{title_path(link)}"


def title_picture_url(link, request):
    """Return the title card's address, new with every card."""
    stamp = int(link.picture_at.timestamp()) if link.picture_at else 0
    return f"{base_url(request)}{title_path(link)}/card.jpg?v={stamp}"


def title_card_or_poster_url(link, request):
    """Return the title's card when it has one, else its poster."""
    if link.picture:
        return title_picture_url(link, request)
    return poster_url_for(link.item, request)


def save_title_picture(link, upload, user):
    """Keep the card a sharer's app drew in place of the last one, noting whose."""
    old = link.picture.name if link.picture else ""
    link.picture.save(f"{secrets.token_hex(16)}.jpg", upload, save=False)
    link.picture_by = user
    link.picture_at = timezone.now()
    link.save(update_fields=["picture", "picture_by", "picture_at"])
    if old:
        link.picture.storage.delete(old)


# Profiles: /@<user>. Anyone may share a public profile; a private account only its own,
# and its link carries the key. Only the owner's app sends the card.


def profile_is_public(user):
    """Return whether anyone may see the profile's card: a public account."""
    return not user.profile_private


def can_share_profile(user, viewer):
    """Return whether the viewer gets a share button on the profile."""
    is_owner = viewer is not None and viewer.is_authenticated and viewer.id == user.id
    return is_owner or profile_is_public(user)


def profile_link_for(user):
    """Return the profile's link, made the first time it's shared."""
    link, _ = ProfileShare.objects.get_or_create(
        user=user,
        defaults={"key": secrets.token_urlsafe(9)},
    )
    return link


def profile_fingerprint(user):
    """Return a hash of what a profile card shows: name, photo, picture and picks."""
    picks = ",".join(str(item.pk) for item in hall_of_fame.picks(user))
    parts = [
        user.display_name or "",
        user.username,
        user.profile_picture.name if user.profile_picture else "",
        user.profile_backdrop_url or "",
        str(user.profile_backdrop_item_id or ""),
        picks,
    ]
    return hashlib.sha256("\n".join(parts).encode()).hexdigest()


def profile_preview_title(user):
    """Return a profile link preview's title: "Armaan (@armaan) on Spine"."""
    name = (user.display_name or "").strip()
    who = f"{name} (@{user.username})" if name and name != user.username else f"@{user.username}"
    return f"{who} on Spine"


def profile_opens_for(link, key):
    """Return whether a profile link shows its card: public, or with the key."""
    if profile_is_public(link.user):
        return True
    return bool(key) and secrets.compare_digest(str(key), link.key)


def profile_has_fresh_picture(link):
    """Return whether the card was drawn from the profile as it is now."""
    return bool(link.picture) and link.picture_fingerprint == profile_fingerprint(link.user)


def save_profile_picture(link, upload):
    """Keep the profile card the owner's app drew, in place of the last one."""
    old = link.picture.name if link.picture else ""
    link.picture.save(f"{secrets.token_hex(16)}.jpg", upload, save=False)
    link.picture_fingerprint = profile_fingerprint(link.user)
    link.save(update_fields=["picture", "picture_fingerprint"])
    if old:
        link.picture.storage.delete(old)


def profile_path(link):
    """Return the profile link's path: /@armaan."""
    return f"/@{quote(link.user.username)}"


def _profile_key_query(link):
    return "" if profile_is_public(link.user) else f"s={link.key}"


def profile_url(link, request):
    """Return the profile link to send: its key too for a private account."""
    query = _profile_key_query(link)
    return f"{base_url(request)}{profile_path(link)}" + (f"?{query}" if query else "")


def profile_picture_url(link, request):
    """Return the profile card's address, new with every card."""
    query = "&".join(
        part
        for part in (_profile_key_query(link), f"v={link.picture_fingerprint[:12]}")
        if part
    )
    return f"{base_url(request)}{profile_path(link)}/card.jpg?{query}"


def profile_card_or_photo_url(link, request):
    """Return the profile card while it shows the profile as it is, else its photo."""
    if profile_has_fresh_picture(link):
        return profile_picture_url(link, request)
    photo = link.user.profile_picture
    return image_url(request, photo) if photo else image_url(request, None)
