"""The notifications page, and the pushes that go with it.

Follows, likes on your posts, comments on them and replies to your comments each get a
line on your notifications page. Pushes follow your switches (Settings): the page lists
everything either way. Likes on one post share a line, and a like waits a minute before
it pushes so an unlike in that time sends nothing.
"""

from django.db import transaction
from django.db.models import Q
from django.utils import timezone

from api.pagination import StandardResultsSetPagination
from api.serializers.common import artwork_from_item, user_summary
from app import exposure
from app.curation import prime_curated_artwork
from app.models import DiaryEntry, Item, MediaTypes
from lists.models import CustomList
from social import push
from social.models import ContentLike, Notification, ProgressPost, SocialAuditLog

# How long a like waits before it pushes.
LIKE_PUSH_DELAY = 60
# How much of a comment a line or a push quotes.
QUOTE_LENGTH = 140
# The most unseen lines the count reads; the profile row shows at most this.
UNSEEN_LIMIT = 99


# Writing lines and sending pushes.


def followed(actor, target, *, pending):
    """Tell ``target`` that ``actor`` followed them, or asked to."""
    if pending:
        _bump(target, actor, Notification.FOLLOW_REQUEST)
        if target.push_follows:
            push.notify(target, f"{_name(actor)} wants to follow you.", {"kind": "follow_requests"})
        return
    Notification.objects.filter(recipient=target, actor=actor, kind=Notification.FOLLOW_REQUEST).delete()
    _bump(target, actor, Notification.FOLLOW)
    if target.push_follows:
        push.notify(target, f"{_name(actor)} started following you.", _profile_route(actor))


def request_withdrawn(actor, target):
    """Take a request ``actor`` no longer makes off ``target``'s page."""
    Notification.objects.filter(recipient=target, actor=actor, kind=Notification.FOLLOW_REQUEST).delete()


def request_answered(owner, requester, *, accepted):
    """Settle a request on the owner's page; an accepted one tells the requester."""
    Notification.objects.filter(recipient=owner, actor=requester, kind=Notification.FOLLOW_REQUEST).delete()
    if not accepted:
        return
    # The owner just let them in, so this line starts out seen.
    Notification.objects.get_or_create(
        recipient=owner,
        actor=requester,
        kind=Notification.FOLLOW,
        defaults={"seen": True},
    )
    _bump(requester, owner, Notification.FOLLOW_ACCEPTED)
    if requester.push_follows:
        push.notify(requester, f"{_name(owner)} accepted your follow request.", _profile_route(owner))


def liked(like, owner):
    """Put a like on its post's line, and push it a minute later."""
    if owner is None or owner.id == like.user_id:
        return
    line = Notification.objects.filter(
        recipient=owner,
        kind=Notification.LIKE,
        target_type=like.target_type,
        target_id=like.target_id,
    ).first()
    if line is None:
        # Likes from before this line were never pushed and never will be.
        earlier = _likes_on(like.target_type, like.target_id).exclude(id=like.id).order_by("-id").first()
        line = Notification.objects.create(
            recipient=owner,
            actor=like.user,
            kind=Notification.LIKE,
            target_type=like.target_type,
            target_id=like.target_id,
            pushed_like_id=earlier.id if earlier else 0,
        )
    else:
        line.actor = like.user
        line.created_at = like.created_at
        line.seen = False
        line.save(update_fields=["actor", "created_at", "seen"])
    # Liking the same post again (after taking a like back) pushes nothing new.
    liked_before = SocialAuditLog.objects.filter(
        actor=like.user,
        action="like",
        target_type=like.target_type,
        target_id=like.target_id,
    ).exists()
    if owner.push_likes and push.is_configured() and not liked_before:
        # Imported here: the task module imports this one.
        from social.tasks import send_like_push

        line_id, like_id = line.id, like.id
        transaction.on_commit(lambda: send_like_push.apply_async((line_id, like_id), countdown=LIKE_PUSH_DELAY))


def unliked(user, target_type, target_id):
    """Take a like off its post's line, and the line off the page when none are left."""
    line = Notification.objects.filter(
        kind=Notification.LIKE,
        target_type=target_type,
        target_id=target_id,
        actor=user,
    ).first()
    if line is None:
        return
    latest = (
        _likes_on(target_type, target_id).exclude(user_id=line.recipient_id).select_related("user").order_by("-id").first()
    )
    if latest is None:
        line.delete()
        return
    line.actor = latest.user
    line.save(update_fields=["actor"])


def send_like_push(line_id, like_id):
    """Push the likes a line got since its last push, unless a later like will."""
    line = Notification.objects.select_related("recipient").filter(id=line_id, kind=Notification.LIKE).first()
    if line is None or not line.recipient.push_likes:
        return 0
    likes = _likes_for(line)
    if likes.filter(id__gt=like_id).exists():
        return 0
    new = list(likes.filter(id__gt=line.pushed_like_id or 0).select_related("user").order_by("-id"))
    target = _targets([line]).get((line.target_type, line.target_id))
    if not new or target is None:
        return 0
    line.pushed_like_id = new[0].id
    line.save(update_fields=["pushed_like_id"])
    text, _ = _like_text([like.user for like in new[:2]], len(new), target)
    return push.send(line.recipient_id, text, target["route"])


def commented(comment, *, owner, replied_to=None):
    """Tell the post's owner about a comment, and an author about a reply to theirs."""
    commenter = comment.user
    if replied_to is not None and replied_to.id != commenter.id:
        _comment_line(comment, replied_to, Notification.REPLY)
    if owner.id not in {commenter.id, getattr(replied_to, "id", None)}:
        _comment_line(comment, owner, Notification.COMMENT)


def comment_removed(comment):
    """Take a deleted comment's lines off every page."""
    Notification.objects.filter(comment=comment).delete()


def _comment_line(comment, recipient, kind):
    target_type, target_id = comment.target
    line = Notification.objects.create(
        recipient=recipient,
        actor=comment.user,
        kind=kind,
        target_type=target_type,
        target_id=target_id,
        comment=comment,
    )
    if not recipient.push_comments or not Notification.objects.visible_to(recipient).filter(id=line.id).exists():
        return
    target = _targets([line]).get((line.target_type, line.target_id))
    if target is not None:
        text, _ = _comment_text(line, target)
        push.notify(recipient, text, _comment_route(target))


def _bump(recipient, actor, kind):
    """Put a follow line at the top of the page, unseen, keeping one per person."""
    line, created = Notification.objects.get_or_create(recipient=recipient, actor=actor, kind=kind)
    if not created:
        line.created_at = timezone.now()
        line.seen = False
        line.save(update_fields=["created_at", "seen"])


# Reading the page.


def page_response(request):
    """Return a page of the signed-in person's notifications, newest first."""
    lines = Notification.objects.visible_to(request.user).select_related("actor", "comment")
    paginator = StandardResultsSetPagination()
    page = paginator.paginate_queryset(lines, request)
    targets = _targets(page, request=request)
    likers = _likers(page, request.user)
    rows = [_row(line, targets, likers, request) for line in page]
    return paginator.get_paginated_response([row for row in rows if row is not None])


def unseen_count(user):
    """Return how many unseen lines the page would draw: the profile row's number.

    Read through the page's own rows, so a line the page leaves out (a like whose
    likers are all blocked, say) never counts. Takes a user or a user id.
    """
    lines = list(
        Notification.objects.visible_to(user)
        .filter(seen=False)
        .select_related("actor", "comment")[:UNSEEN_LIMIT],
    )
    targets = _targets(lines)
    likers = _likers(lines, user)
    return sum(_row(line, targets, likers, None) is not None for line in lines)


def mark_seen(user):
    """Mark every line seen, as opening the page does."""
    Notification.objects.filter(recipient=user, seen=False).update(seen=True)


def _row(line, targets, likers, request):
    actors = [line.actor]
    count = 1
    target = None
    if line.target_type:
        target = targets.get((line.target_type, line.target_id))
        if target is None:
            # Its post is gone, or its type is switched off.
            return None
    if line.kind == Notification.LIKE:
        actors, count = likers.get((line.target_type, line.target_id), ([], 0))
        if not actors:
            return None
        text, bold = _like_text(actors, count, target)
    elif line.kind in {Notification.COMMENT, Notification.REPLY}:
        text, bold = _comment_text(line, target)
    else:
        text, bold = _follow_text(line)
    if line.kind in {Notification.COMMENT, Notification.REPLY}:
        route = _comment_route(target)
    elif target:
        route = target["route"]
    else:
        route = {"kind": "follow_requests"} if line.kind == Notification.FOLLOW_REQUEST else _profile_route(line.actor)
    return {
        "id": line.id,
        "kind": line.kind,
        "text": text,
        "bold": bold,
        "actors": [user_summary(actor, request=request) for actor in actors],
        "actor_count": count,
        "poster_url": target["poster_url"] if target else None,
        "route": route,
        "seen": line.seen,
        "created_at": line.created_at,
    }


def _likers(lines, viewer):
    """Return each liked post's two latest likers and how many like it, by post."""
    keys = {(line.target_type, line.target_id) for line in lines if line.kind == Notification.LIKE}
    if not keys:
        return {}
    query = Q()
    for target_type, target_id in keys:
        query |= Q(target_type=target_type, target_id=target_id)
    likes = (
        ContentLike.objects.filter(query)
        .exclude(user=viewer)
        .exclude(user__blocks_sent__blocked=viewer)
        .exclude(user__blocks_received__blocker=viewer)
        .select_related("user")
        .order_by("-created_at", "-id")
    )
    found = {}
    for like in likes:
        people, count = found.get((like.target_type, like.target_id), ([], 0))
        if len(people) < 2:
            people.append(like.user)
        found[(like.target_type, like.target_id)] = (people, count + 1)
    return found


def _targets(lines, request=None):
    """Return what each line's post is called, its poster, and what a tap opens."""
    ids = {kind: set() for kind in (ContentLike.DIARY_ENTRY, ContentLike.CUSTOM_LIST, ContentLike.PROGRESS_POST)}
    for line in lines:
        if line.target_type in ids:
            ids[line.target_type].add(line.target_id)
    targets = {}
    types = set(exposure.media_types())
    entries = list(DiaryEntry.objects.filter(id__in=ids[ContentLike.DIARY_ENTRY]).select_related("item"))
    posts = list(ProgressPost.objects.filter(id__in=ids[ContentLike.PROGRESS_POST]).select_related("change"))
    post_items = _post_items(posts)
    prime_curated_artwork([entry.item for entry in entries] + list(post_items.values()))
    for entry in entries:
        if entry.item.media_type in types:
            targets[(ContentLike.DIARY_ENTRY, entry.id)] = {
                "title": entry.item.title,
                "phrase": "your {title} log",
                "poster_url": artwork_from_item(entry.item, request=request)["poster_url"],
                "route": {"kind": "log", "id": entry.id},
                "spoilers": entry.contains_spoilers,
            }
    for post in posts:
        item = post_items.get(post.id)
        address = _post_address(post, item)
        if item is not None and item.media_type in types and address is not None:
            targets[(ContentLike.PROGRESS_POST, post.id)] = {
                "title": item.title,
                "phrase": "your progress on {title}",
                "poster_url": artwork_from_item(item, request=request)["poster_url"],
                "route": {"kind": "progress", "id": address},
                "spoilers": bool(post.change and post.change.contains_spoilers),
            }
    for custom_list in CustomList.objects.filter(id__in=ids[ContentLike.CUSTOM_LIST]):
        targets[(ContentLike.CUSTOM_LIST, custom_list.id)] = {
            "title": custom_list.name,
            "phrase": "your list {title}",
            "poster_url": None,
            "route": {"kind": "list", "id": custom_list.id},
            "spoilers": False,
        }
    return targets


def _post_items(posts):
    """Return the title each day's progress is on, by post id."""
    item_ids = {}
    shows = {}
    for post in posts:
        kind, _, rest = post.title_key.partition(":")
        if kind == "item" and rest.isdigit():
            item_ids[post.id] = int(rest)
        elif kind == "tv":
            source, _, media_id = rest.partition(":")
            shows[post.id] = (source, media_id)
    items = Item.objects.in_bulk(set(item_ids.values()))
    found = {post_id: items[item_id] for post_id, item_id in item_ids.items() if item_id in items}
    if shows:
        show_query = Q()
        for source, media_id in set(shows.values()):
            show_query |= Q(source=source, media_id=media_id)
        tv = {
            (item.source, item.media_id): item
            for item in Item.objects.filter(
                show_query,
                media_type=MediaTypes.TV.value,
                season_number=None,
                episode_number=None,
            )
        }
        for post_id, key in shows.items():
            if key in tv:
                found[post_id] = tv[key]
    return found


def _post_address(post, item):
    """Return the id that opens a day's progress, as the feed's ``object.id`` does."""
    if post.change_id:
        return post.change_id
    # Imported here: the activity module is large and this is its only use.
    from api.services import activity

    if item is None or item.pk > activity.ITEM_LIMIT or post.actor_id > activity.USER_LIMIT:
        return None
    day_bits = activity.DAY_BITS
    return (post.actor_id << (activity.ITEM_BITS + day_bits)) | (item.pk << day_bits) | post.day.toordinal()


# Wording: one sentence per line, the same on the page and in the push. ``bold`` lists
# the parts the page draws in bold: the people and the title.


def _follow_text(line):
    name = _name(line.actor)
    sentence = {
        Notification.FOLLOW: "{name} started following you.",
        Notification.FOLLOW_REQUEST: "{name} wants to follow you.",
        Notification.FOLLOW_ACCEPTED: "{name} accepted your follow request.",
    }[line.kind]
    return sentence.format(name=name), [name]


def _like_text(actors, count, target):
    names = [_name(actor) for actor in actors]
    if count == 1:
        people = names[0]
    elif count == 2 and len(names) == 2:
        people = f"{names[0]} and {names[1]}"
    else:
        others = count - 1
        people = f"{names[0]} and {others} {'other' if others == 1 else 'others'}"
        names = names[:1]
    title = target["title"]
    return f"{people} liked {target['phrase'].format(title=title)}.", [*names, title]


def _comment_text(line, target):
    name = _name(line.actor)
    title = target["title"]
    if line.kind == Notification.REPLY:
        sentence = f"{name} replied to your comment on {title}"
    else:
        sentence = f"{name} commented on {target['phrase'].format(title=title)}"
    body = " ".join(line.comment.body.split()) if line.comment else ""
    if target["spoilers"] or not body:
        return f"{sentence}.", [name, title]
    if len(body) > QUOTE_LENGTH:
        body = body[: QUOTE_LENGTH - 1].rstrip() + "…"
    return f"{sentence}: “{body}”", [name, title]


def _comment_route(target):
    """Return what a tap on a comment opens; a list's comments are over its page."""
    route = target["route"]
    return {**route, "comments": True} if route["kind"] == "list" else route


def _likes_on(target_type, target_id):
    return ContentLike.objects.filter(target_type=target_type, target_id=target_id)


def _likes_for(line):
    """Return the likes a line's owner sees: not their own, nobody across a block."""
    owner = line.recipient
    return (
        _likes_on(line.target_type, line.target_id)
        .exclude(user=owner)
        .exclude(user__blocks_sent__blocked=owner)
        .exclude(user__blocks_received__blocker=owner)
    )


def _name(user):
    return user.display_name or user.username


def _profile_route(user):
    return {"kind": "profile", "username": user.username}
