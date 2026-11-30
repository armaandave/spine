"""The public side of share links (api.services.sharing).

The page a link opens for someone without Spine, its card, and the file that tells
iPhones Spine opens these links.
"""

from django.conf import settings
from django.contrib.auth.decorators import login_not_required
from django.http import FileResponse, Http404, JsonResponse
from django.shortcuts import render
from django.views.decorators.http import require_GET

from api.services import sharing
from app import single_weight

PAGE = "social/share_page.html"
HALF = 0.5


def _stars(entry):
    """Return a log's rating as stars: "★★★★½". Ratings are stored 0-10."""
    stars = float(single_weight.rating_to_wire(entry.rating) or 0)
    if stars <= 0:
        return ""
    whole = int(stars)
    return "★" * whole + ("½" if stars - whole >= HALF else "")


@login_not_required
@require_GET
def share_page(request, username, kind, slug):
    """Show a shared log: its card (or poster) and Get Spine."""
    link = sharing.find(username, kind, slug)
    context = {"get_app_url": settings.SPINE_GET_APP_URL}
    if link is None:
        return render(request, PAGE, {**context, "state": "missing"}, status=404)
    if link.entry is None:
        deleted = {**context, "state": "deleted", "title": link.title}
        return render(request, PAGE, deleted, status=410)
    if not sharing.opens_for(link, request.GET.get("s", "")):
        return render(request, PAGE, {**context, "state": "private"}, status=404)

    entry = link.entry
    stars = _stars(entry)
    byline = f"{entry.user.username} on Spine"
    context.update(
        {
            "state": "open",
            "title": sharing.display_title(entry),
            "preview_title": sharing.preview_title(entry),
            "description": " · ".join(part for part in (stars, byline) if part),
            "image_url": sharing.card_or_poster_url(link, request),
            "is_card": sharing.has_fresh_picture(link),
            "page_url": sharing.url(link, request),
            "username": entry.user.username,
            "stars": stars,
        },
    )
    return render(request, PAGE, context)


@login_not_required
@require_GET
def share_card(request, username, kind, slug):
    """Send a link's card, to anyone the link opens for."""
    link = sharing.find(username, kind, slug)
    key = request.GET.get("s", "")
    if link is None or not link.picture or not sharing.opens_for(link, key):
        raise Http404
    response = FileResponse(link.picture.open("rb"), content_type="image/jpeg")
    # A card only a key opens stays out of shared caches: it goes when its log does.
    public = sharing.is_public(link.entry)
    response["Cache-Control"] = "public, max-age=300" if public else "private, no-store"
    return response


@login_not_required
@require_GET
def apple_app_site_association(request):  # noqa: ARG001
    """Tell iPhones Spine opens share links (/@...); their cards stay on the web."""
    card = {"/": "/@*/*/*/card.jpg", "exclude": True, "comment": "A link's card"}
    log = {"/": "/@*", "comment": "A shared log"}
    details = {"appIDs": list(settings.SHARE_APP_IDS), "components": [card, log]}
    return JsonResponse({"applinks": {"details": [details]}})
