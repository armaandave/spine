from django.contrib.auth import get_user_model
from django.db import IntegrityError, transaction
from django.http import Http404
from django.shortcuts import get_object_or_404
from rest_framework.exceptions import NotFound, ValidationError

from api.exceptions import MutationReused
from api.permissions import can_view_user_profile, user_blocks, users_blocked
from api.services import notifications
from app import single_weight
from app.models import DiaryEntry
from lists.models import CustomList
from social import push
from social.models import (
    Block,
    Comment,
    ContentLike,
    Follow,
    FollowStatus,
    ProgressPost,
    SocialAuditLog,
    UserReport,
    Visibility,
)


def follow_user(actor, username):
    """Follow a user, or ask to when their account is private.

    Following again keeps an accepted follow, and accepts a request to an account that
    has since gone public. A new follow or request pushes to the person followed.
    """
    User = get_user_model()
    target = get_object_or_404(User, username=username)
    if target == actor or users_blocked(actor, target):
        raise Http404
    status = FollowStatus.PENDING if target.profile_private else FollowStatus.ACCEPTED
    follow, created = Follow.objects.get_or_create(
        from_user=actor,
        to_user=target,
        defaults={"status": status},
    )
    if not created:
        if follow.status == FollowStatus.ACCEPTED or status == FollowStatus.PENDING:
            return follow
        follow.status = FollowStatus.ACCEPTED
        follow.save(update_fields=["status", "updated_at"])
    SocialAuditLog.objects.create(
        actor=actor,
        action="follow" if status == FollowStatus.ACCEPTED else "follow_request",
        target_user=target,
    )
    notifications.followed(actor, target, pending=status == FollowStatus.PENDING)
    return follow


def unfollow_user(actor, username):
    """Unfollow a user, or take back a request to follow them."""
    User = get_user_model()
    target = get_object_or_404(User, username=username)
    Follow.objects.filter(from_user=actor, to_user=target).delete()
    notifications.request_withdrawn(actor, target)
    SocialAuditLog.objects.create(actor=actor, action="unfollow", target_user=target)


def answer_follow_request(owner, request_id, accept):
    """Accept or decline a request to follow ``owner``; accepting tells them."""
    follow = get_object_or_404(
        Follow.objects.select_related("from_user"),
        id=request_id,
        to_user=owner,
        status=FollowStatus.PENDING,
    )
    requester = follow.from_user
    if accept:
        follow.status = FollowStatus.ACCEPTED
        follow.save(update_fields=["status", "updated_at"])
        SocialAuditLog.objects.create(actor=owner, action="follow_request_accept", target_user=requester)
    else:
        follow.delete()
        SocialAuditLog.objects.create(actor=owner, action="follow_request_reject", target_user=requester)
    notifications.request_answered(owner, requester, accepted=accept)


def remove_follower(owner, username):
    """Stop a user following ``owner``, without telling them."""
    User = get_user_model()
    follower = get_object_or_404(User, username=username)
    Follow.objects.filter(from_user=follower, to_user=owner).delete()
    SocialAuditLog.objects.create(actor=owner, action="remove_follower", target_user=follower)


def report_user(reporter, username):
    """Report a user to the project owner, who gets a push about it."""
    User = get_user_model()
    reported = get_object_or_404(User, username=username)
    if reported == reporter or user_blocks(reported, reporter):
        raise Http404
    report = UserReport.objects.create(reporter=reporter, reported=reported)
    SocialAuditLog.objects.create(actor=reporter, action="report", target_user=reported)
    for owner in User.objects.filter(is_superuser=True, is_active=True).exclude(id=reported.id):
        push.notify(owner, f"{_name(reporter)} reported @{reported.username}.", _profile_route(reported))
    return report


def _name(user):
    return user.display_name or user.username


def _profile_route(user):
    return {"kind": "profile", "username": user.username}


def block_user(actor, username):
    """Block a user and remove follow edges both ways."""
    User = get_user_model()
    target = get_object_or_404(User, username=username)
    if target == actor:
        raise Http404
    with transaction.atomic():
        block, _ = Block.objects.get_or_create(blocker=actor, blocked=target)
        Follow.objects.filter(from_user__in=[actor, target], to_user__in=[actor, target]).delete()
        SocialAuditLog.objects.create(actor=actor, action="block", target_user=target)
    return block


def unblock_user(actor, username):
    """Remove a block."""
    User = get_user_model()
    target = get_object_or_404(User, username=username)
    Block.objects.filter(blocker=actor, blocked=target).delete()
    SocialAuditLog.objects.create(actor=actor, action="unblock", target_user=target)


def set_like(user, *, target_type, target_id, liked):
    """Create/delete a like for a supported target, telling its owner on their page."""
    owner = None
    if target_type == ContentLike.DIARY_ENTRY:
        entry = get_object_or_404(DiaryEntry.objects.select_related("user"), id=target_id)
        if not _can_view_diary_entry(user, entry):
            raise Http404
        owner = entry.user
    elif target_type == ContentLike.CUSTOM_LIST:
        owner = viewable_list(user, target_id).owner
    elif target_type == ContentLike.PROGRESS_POST:
        post = get_object_or_404(ProgressPost.objects.select_related("actor"), id=target_id)
        if not can_view_user_profile(user, post.actor):
            raise Http404
        owner = post.actor
    if liked:
        like, created = ContentLike.objects.get_or_create(
            user=user,
            target_type=target_type,
            target_id=target_id,
        )
        if created:
            notifications.liked(like, owner)
        action = "like"
    else:
        deleted, _ = ContentLike.objects.filter(
            user=user,
            target_type=target_type,
            target_id=target_id,
        ).delete()
        if deleted:
            notifications.unliked(user, target_type, target_id)
        action = "unlike"
    SocialAuditLog.objects.create(
        actor=user,
        action=action,
        target_type=target_type,
        target_id=target_id,
    )
    return {
        "liked": liked,
        "like_count": ContentLike.objects.filter(
            target_type=target_type,
            target_id=target_id,
        ).count(),
    }


def viewable_diary_entry(viewer, entry_id):
    """Return a log the viewer may see, or 404."""
    entry = get_object_or_404(DiaryEntry.objects.select_related("user", "item"), id=entry_id)
    if not _can_view_diary_entry(viewer, entry):
        raise Http404
    return entry


def viewable_list(viewer, list_id):
    """Return a list the viewer may open, or 404."""
    custom_list = get_object_or_404(
        CustomList.objects.select_related("owner").prefetch_related("collaborators"),
        id=list_id,
    )
    if users_blocked(viewer, custom_list.owner) or (
        custom_list.visibility == CustomList.Visibility.PRIVATE and not custom_list.user_can_view(viewer)
    ):
        raise Http404
    return custom_list


def add_comment(user, body, *, owner, parent_id=None, mutation_id=None, **target):
    """Comment on something of ``owner``'s the user can see, or reply to a comment.

    ``target`` is the comment's field for what it's on: a log, a day's progress or a
    list. A reply to a reply joins its thread, so replies stay one level deep. The
    comment and its notifications save together, once per ``mutation_id``.
    """
    sent = {"body": body, "parent_id": parent_id, **target}
    posted = _posted_comment(user, mutation_id, **sent)
    if posted is not None:
        return posted
    try:
        with transaction.atomic():
            parent = _locked_thread(user, parent_id, target) if parent_id is not None else None
            comment = Comment.objects.create(user=user, body=body, parent=parent, mutation_id=mutation_id, **target)
            replied_to = (
                get_user_model().objects.filter(comments__id=parent_id).first() if parent_id is not None else None
            )
            notifications.commented(comment, owner=owner, replied_to=replied_to)
            target_type, target_id = comment.target
            SocialAuditLog.objects.create(actor=user, action="comment", target_type=target_type, target_id=target_id)
    except IntegrityError:
        # The same send, twice at once: the other one saved it.
        posted = _posted_comment(user, mutation_id, **sent)
        if posted is None:
            raise
        return posted
    return comment


def _posted_comment(user, mutation_id, *, body, parent_id, **target):
    """Return the comment this send already posted, or None if it hasn't."""
    if mutation_id is None:
        return None
    comment = Comment.objects.filter(user=user, mutation_id=mutation_id).first()
    if comment is None:
        return None
    if comment.is_deleted:
        raise NotFound
    # A reply to a reply joined its thread, so this send's would have too.
    thread_id = Comment.objects.filter(id=parent_id).values_list("parent_id", flat=True).first() or parent_id
    same_post = all(getattr(comment, field) == value for field, value in target.items())
    if comment.body != body or comment.parent_id != thread_id or not same_post:
        raise MutationReused(detail="Your comment was already posted before you changed it.")
    return comment


def _locked_thread(user, comment_id, target):
    """Return the thread a reply to ``comment_id`` joins, locked until it's saved.

    A delete takes the same lock, so it can't remove the thread from under a new reply.
    """
    target = (
        Comment.objects.visible_to(user)
        .filter(id=comment_id, **target)
        .values("parent_id", "is_deleted")
        .first()
    )
    if target and not target["is_deleted"]:
        thread = Comment.objects.select_for_update().filter(id=target["parent_id"] or comment_id).first()
        if thread and not (thread.id == comment_id and thread.is_deleted):
            return thread
    raise ValidationError({"parent_id": "That comment isn't here anymore."})


def can_delete_comment(user, comment):
    """Let a comment's author, the post's owner, and admins delete it."""
    return user.is_staff or user.id in {comment.user_id, comment.target_owner_id}


def delete_comment(user, comment_id):
    """Delete a comment the user can see and is allowed to remove."""
    with transaction.atomic():
        # Lock the thread's top comment, as a reply does: no reply lands mid-delete.
        thread_id = Comment.objects.filter(id=comment_id).values_list("parent_id", flat=True).first()
        list(Comment.objects.select_for_update().filter(id=thread_id or comment_id))
        _delete_comment(user, comment_id)


def _delete_comment(user, comment_id):
    comment = get_object_or_404(
        Comment.objects.visible_to(user).select_related("diary_entry", "progress_post", "custom_list"),
        id=comment_id,
        is_deleted=False,
    )
    if not can_delete_comment(user, comment):
        raise Http404
    target_type, target_id = comment.target
    SocialAuditLog.objects.create(
        actor=user,
        action="comment_delete",
        target_user=comment.user,
        target_type=target_type,
        target_id=target_id,
    )
    if comment.replies.exists():
        # Its replies still need something to answer: it stays as "Comment deleted".
        comment.body = ""
        comment.is_deleted = True
        comment.save(update_fields=["body", "is_deleted"])
        notifications.comment_removed(comment)
        return
    comment.delete()
    parent = comment.parent
    if parent and parent.is_deleted and not parent.replies.exists():
        parent.delete()


def _can_view_diary_entry(viewer, entry):
    if not can_view_user_profile(viewer, entry.user):
        return False
    if viewer == entry.user:
        return True
    if single_weight.uses_half_star_rating(entry.item):
        return True
    if entry.visibility == Visibility.PUBLIC:
        return True
    return entry.visibility == Visibility.FOLLOWERS and Follow.objects.filter(
        from_user=viewer,
        to_user=entry.user,
        status=FollowStatus.ACCEPTED,
    ).exists()
