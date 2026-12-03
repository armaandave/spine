"""What a change finds already there, so his line can say what it was.

"gave past lives a 4.5" on a film they logged on Tuesday with a 4 is not a new thing
for them: it changes what is there, and his line says so ("you logged it tuesday with a
4. make it a 4.5?"). It is read just before each call of a dry run, so it is what that
call really starts from, including what an earlier call of the same round did.
"""

import re
from dataclasses import dataclass, replace
from datetime import date

from ai import tools
from ai.models import Change
from api.serializers.common import find_item
from app.models import DiaryEntry
from lists.models import CustomListItem

# The path of the call that takes a title off a list, as an undo of an add keeps it.
TAKES_OFF = re.compile(r"^lists/(?P<list_id>\d+)/items/(?P<item_id>\d+)/$")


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
    # The number a list stores for a title taken off it, to draw it where it was.
    position: int | None = None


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


def where(list_id, item_id):
    """Return the position a list stores for a title, or None when it isn't on it."""
    row = CustomListItem.objects.filter(custom_list_id=list_id, item_id=item_id).first()
    return None if row is None else Was(position=row.position)


def taken_off(args, context):
    """Return where a title stands on the list a call takes it off."""
    item = find_item(tools.title_ref(args))
    list_id = tools.read_whole(args, "list_id", required=True, low=1)
    return None if item is None else where(list_id, item.pk)


def undoing(args, context):
    """Return where a title stands on the list an undo takes it off, if it takes one.

    Undoing an add is a removal: the change keeps the call that does it.
    """
    change = Change.objects.filter(pk=tools.read_whole(args, "change_id", low=1), user=context.user).first()
    for call in change.undo if change is not None else []:
        found = TAKES_OFF.match(call.get("path") or "")
        if found and call.get("method") == "DELETE":
            return where(int(found["list_id"]), int(found["item_id"]))
    return None


READERS = {
    "edit_log": edited,
    "log": logged,
    "rate": standing,
    "set_status": standing,
    "update_progress": standing,
    "move_in_list": listed,
    "remove_from_list": taken_off,
    "undo": undoing,
}
