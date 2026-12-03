"""What a change finds already there, so his line can say what it was.

"gave past lives a 4.5" on a film they logged on Tuesday with a 4 is not a new thing
for them: it changes what is there, and his line says so ("you logged it tuesday with a
4. make it a 4.5?"). It is read just before each call of a dry run, so it is what that
call really starts from, including what an earlier call of the same round did.
"""

from dataclasses import dataclass, replace
from datetime import date

from ai import tools
from api.serializers.common import find_item
from app.models import DiaryEntry


@dataclass
class Was:
    """What a call found: the log it edits, the logs a title has, or where it stood."""

    # A log: its day, its stars (or None) and whether it has a heart.
    day: date | None = None
    stars: float | None = None
    hearted: bool = False
    # A title's logs before a new one: how many there are.
    logs: int = 0
    # A title's status, how far along it is ("12/24 episodes"), or its place on a list.
    status: str | None = None
    progress: str | None = None
    place: int | None = None


def read(call, user, request, chat):
    """Return what this call finds there before it runs, or None if nothing is."""
    reader = READERS.get(call["tool"])
    if reader is None:
        return None
    try:
        return reader(call["args"], tools.Context(user=user, request=request, chat=chat))
    except tools.ToolError:
        # The call itself will fail the same way and say why: there is nothing to read.
        return None


def stars_of(rating):
    """Return a stored rating (0 to 10) as stars, or None."""
    return None if rating is None else float(rating) / 2


def of_log(entry):
    """Return what a diary entry holds: its day, stars and heart."""
    return Was(day=date.fromisoformat(tools.day_text(entry.consumed_at)), stars=stars_of(entry.rating), hearted=entry.liked)


def edited(args, context):
    """Return the log an edit starts from."""
    entry = DiaryEntry.objects.filter(pk=tools.read_whole(args, "log_id", low=1), user=context.user).first()
    return None if entry is None else of_log(entry)


def logged(args, context):
    """Return the logs a title already has, the latest one first."""
    item = find_item(tools.title_ref(args))
    logs = DiaryEntry.objects.filter(user=context.user, item=item) if item is not None else DiaryEntry.objects.none()
    latest = logs.order_by("-consumed_at").first()
    if latest is None:
        return None
    return replace(of_log(latest), logs=logs.count())


def standing(args, context):
    """Return where a title stands in their library: its status, stars and progress."""
    facts = tools.tracking_facts(tools.tracking_state(context, tools.show_ref(args)))
    if not facts:
        return None
    return Was(status=facts.get("status"), stars=facts.get("your_stars"), progress=facts.get("progress"))


def listed(args, context):
    """Return the place a title has on a ranked list."""
    order = tools.list_order(context, tools.read_whole(args, "list_id", required=True, low=1))
    item = find_item(tools.title_ref(args))
    if not order or item is None or item.pk not in order:
        return None
    return Was(place=order.index(item.pk) + 1)


READERS = {
    "edit_log": edited,
    "log": logged,
    "rate": standing,
    "set_status": standing,
    "update_progress": standing,
    "move_in_list": listed,
}
