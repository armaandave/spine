"""The public side of share links (api.services.sharing).

The page a link opens for someone without Spine, its card, and the file that tells
iPhones Spine opens these links.
"""

from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.decorators import login_not_required
from django.http import FileResponse, Http404, JsonResponse
from django.shortcuts import render
from django.views.decorators.http import require_GET

from api.services import sharing
from app import single_weight
from app.models import MediaTypes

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
    is_list = sharing.is_list_link(link)
    context["noun"] = "list" if is_list else "log"
    if sharing.subject(link) is None:
        deleted = {**context, "state": "deleted", "title": link.title}
        return render(request, PAGE, deleted, status=410)
    if not sharing.opens_for(link, request.GET.get("s", "")):
        return render(request, PAGE, {**context, "state": "private"}, status=404)
    if is_list:
        return render(request, PAGE, {**context, **_list_context(link, request)})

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


def _list_context(link, request):
    custom_list = link.custom_list
    owner = link.user.username
    return {
        "state": "open",
        "title": custom_list.name,
        "preview_title": sharing.list_preview_title(custom_list),
        "description": f"{owner} on Spine",
        "image_url": sharing.card_or_poster_url(link, request),
        "is_card": sharing.has_fresh_picture(link),
        "page_url": sharing.url(link, request),
        "username": owner,
    }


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
    public = sharing.link_is_public(link)
    response["Cache-Control"] = "public, max-age=300" if public else "private, no-store"
    return response


@login_not_required
@require_GET
def title_page(request, kind, slug):
    """Show a shared title: its card (or poster), its name and Get Spine."""
    context = {"get_app_url": settings.SPINE_GET_APP_URL}
    link = sharing.find_title(kind, slug)
    if link is None:
        return render(request, PAGE, {**context, "state": "missing"}, status=404)
    item = link.item
    context.update(
        {
            "state": "open",
            "is_title": True,
            "title": sharing.title_display(item),
            "preview_title": sharing.title_preview_title(item),
            "description": f"{MediaTypes(item.media_type).label} on Spine",
            "subtitle": MediaTypes(item.media_type).label,
            "image_url": sharing.title_card_or_poster_url(link, request),
            "is_card": bool(link.picture),
            "page_url": sharing.title_url(link, request),
        },
    )
    response = render(request, PAGE, context)
    response["Cache-Control"] = "public, max-age=300"
    return response


@login_not_required
@require_GET
def title_card(request, kind, slug):  # noqa: ARG001
    """Send a title's card."""
    link = sharing.find_title(kind, slug)
    if link is None or not link.picture:
        raise Http404
    response = FileResponse(link.picture.open("rb"), content_type="image/jpeg")
    response["Cache-Control"] = "public, max-age=300"
    return response


@login_not_required
@require_GET
def profile_page(request, username):
    """Show a shared profile: its card (or photo, name and handle) and Get Spine."""
    context = {"get_app_url": settings.SPINE_GET_APP_URL, "is_profile": True}
    user = get_user_model().objects.filter(username=username).first()
    if user is None:
        return render(request, PAGE, {**context, "state": "missing"}, status=404)
    # A profile never shared has no link yet; the page reads one without saving it.
    link = sharing.ProfileShare.objects.filter(user=user).first()
    link = link or sharing.ProfileShare(user=user)
    if not sharing.profile_opens_for(link, request.GET.get("s", "")):
        return render(request, PAGE, {**context, "state": "private"}, status=404)
    name = (user.display_name or "").strip() or user.username
    context.update(
        {
            "state": "open",
            "title": name,
            "preview_title": sharing.profile_preview_title(user),
            "description": f"@{user.username} on Spine",
            "image_url": sharing.profile_card_or_photo_url(link, request),
            "is_card": sharing.profile_has_fresh_picture(link),
            "page_url": sharing.profile_url(link, request),
            "username": user.username,
        },
    )
    return render(request, PAGE, context)


@login_not_required
@require_GET
def profile_card(request, username):
    """Send a profile's card, to anyone the link opens for."""
    link = sharing.ProfileShare.objects.filter(user__username=username).first()
    key = request.GET.get("s", "")
    if link is None or not link.picture or not sharing.profile_opens_for(link, key):
        raise Http404
    response = FileResponse(link.picture.open("rb"), content_type="image/jpeg")
    public = sharing.profile_is_public(link.user)
    response["Cache-Control"] = "public, max-age=300" if public else "private, no-store"
    return response


@login_not_required
@require_GET
def apple_app_site_association(request):  # noqa: ARG001
    """Tell iPhones Spine opens share links (/@...); their cards stay on the web."""
    card = {"/": "/@*/*/*/card.jpg", "exclude": True, "comment": "A log link's card"}
    profile_card = {"/": "/@*/card.jpg", "exclude": True, "comment": "A profile's card"}
    link = {"/": "/@*", "comment": "A shared log, list or profile"}
    components = [card, profile_card]
    for kind in sharing.TITLE_KINDS:
        path = f"/{kind}/*/card.jpg"
        components.append({"/": path, "exclude": True, "comment": "A title card"})
    components.extend(
        {"/": f"/{kind}/*", "comment": "A shared title"} for kind in sharing.TITLE_KINDS
    )
    components.append(link)
    details = {"appIDs": list(settings.SHARE_APP_IDS), "components": components}
    return JsonResponse({"applinks": {"details": [details]}})
