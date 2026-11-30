"""Share links: a log's address, who may open it, and the card it shows.

A log shared from the app gets one lasting address, /@<user>/<kind>/<slug>
("/@armaan/film/dune-part-two"). Anyone may open it while the log is public on a
public account; any other log's link carries its `key` (?s=...), so only the people
it was sent to can open it. The app draws the link card and sends it with every share
and after every edit; a card drawn before the log last changed isn't shown, and the
poster stands in until a new one comes.
"""

import secrets
from urllib.parse import parse_qs, quote, unquote, urlsplit

from django.conf import settings
from django.db import IntegrityError, transaction
from django.utils.text import slugify
from PIL import Image, UnidentifiedImageError

from api.serializers.common import image_url, media_summary_from_item
from app import single_weight
from social.models import ShareLink

# The word for each type in an address; any other type is its own word.
KINDS = {
    "movie": "film",
    "tv": "show",
    "season": "show",
    "episode": "show",
    "music": "album",
}
MAX_PICTURE_BYTES = 5 * 1024 * 1024
PICTURE_FORMAT = "JPEG"
ADDRESS_SEGMENTS = 3
MAX_ADDRESS_TRIES = 50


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
        ShareLink.objects.select_related("user", "entry__item", "entry__user")
        .filter(user__username=username, kind=kind, slug=slug)
        .first()
    )


def find_by_url(url):
    """Return the link an address names and the key it carries: (link or None, key)."""
    parts = urlsplit(url or "")
    segments = [unquote(segment) for segment in parts.path.split("/") if segment]
    if len(segments) != ADDRESS_SEGMENTS or not segments[0].startswith("@"):
        return None, ""
    key = (parse_qs(parts.query).get("s") or [""])[0]
    return find(segments[0][1:], segments[1], segments[2]), key


def opens_for(link, key):
    """Return whether the link shows its log: to anyone while public, else the key."""
    if link.entry is None:
        return False
    if is_public(link.entry):
        return True
    return bool(key) and secrets.compare_digest(str(key), link.key)


def has_fresh_picture(link):
    """Return whether the link card was drawn from the log as it is now."""
    entry = link.entry
    return bool(
        link.picture
        and entry is not None
        and link.picture_drawn_for
        and link.picture_drawn_for >= entry.updated_at,
    )


def save_picture(link, upload):
    """Keep the card the app drew in place of the last one, removed once it's saved."""
    old = link.picture.name if link.picture else ""
    link.picture.save(f"{secrets.token_hex(16)}.jpg", upload, save=False)
    link.picture_drawn_for = link.entry.updated_at
    link.title = display_title(link.entry)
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
    if link.entry is not None and is_public(link.entry):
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
    summary = media_summary_from_item(
        link.entry.item,
        request=request,
        user=None,
        include_user_state=False,
    )
    return summary.get("poster_url") or summary.get("image_url") or image_url(request, None)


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
