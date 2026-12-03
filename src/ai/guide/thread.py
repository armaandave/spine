"""The guide's thread as the app reads it, and what the green check does."""

from ai.guide import opening, proposals, replies
from ai.guide.scene import Scene
from ai.models import Chat, Turn

# Turns in a page of the thread, newest last.
PAGE_TURNS = 20


def turn_json(turn):
    """Return a turn as the app decodes it."""
    return {
        "id": turn.pk,
        "said": turn.said,
        "line": turn.line,
        "view": turn.view,
        "replies": replies.fit(turn.replies),
        "state": turn.state,
        "media_type": turn.media_type or None,
        "created_at": turn.created_at.isoformat().replace("+00:00", "Z"),
    }


def guide_chat_of(user):
    """Return the person's guide chat, or None when they have never spoken to him."""
    return Chat.objects.filter(user=user, is_guide=True).first()


def thread_page(user, request, *, before=None, media_type=None):
    """Return the thread's newest turns, oldest first, with the opening on page one.

    The opening is about the kind they chose, when they chose one.
    """
    chat = guide_chat_of(user)
    turns = Turn.objects.filter(chat=chat, done=True) if chat else Turn.objects.none()
    if before is not None:
        turns = turns.filter(pk__lt=before)
    page = list(turns.order_by("-pk")[: PAGE_TURNS + 1])
    has_more = len(page) > PAGE_TURNS
    page = page[:PAGE_TURNS][::-1]
    return {
        "turns": [turn_json(turn) for turn in page],
        "has_more": has_more,
        "opening": None if before is not None else opening.build(user, Scene(user, request), chat, media_type=media_type),
    }


def turn_of(user, turn_id):
    """Return one of the person's finished turns, or None."""
    return Turn.objects.filter(pk=turn_id, chat__user=user, chat__is_guide=True, done=True).first()


def check(user, request, turn, *, yes):
    """Run the waiting change (yes) or drop it (no); return the turn as it stands.

    Raises NothingWaitingError, with the turn, when nothing waits: a second tap, or the
    same turn on another phone.
    """
    if yes:
        return proposals.confirm(turn, scene=Scene(user, request))
    return proposals.drop(turn)


def titles_page(user, request, turn, page):
    """Return one page of everything behind a turn's grid, as the "+N" page reads it.

    A grid with nothing kept behind it is whole as it was shown.
    """
    if not turn.held_ids:
        rows = (turn.view or {}).get("titles", [])
        return {"count": len(rows), "next": None, "results": rows if page == 1 else []}
    # Turns once kept a log with no stars as "None".
    stars = {int(pk): rating for pk, rating in turn.held_stars.items() if rating != "None"}
    return Scene(user, request).titles_page(turn.held_ids, page, stars=stars)
