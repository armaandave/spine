"""What a change finds already there, so his line can say what it was.

"gave past lives a 4.5" on a film they logged on Tuesday with a 4 is not a new thing
for them: it changes what is there, and his line says so ("you logged it tuesday with a
4. make it a 4.5?"). It is read just before each call of a dry run, so it is what that
call really starts from, including what an earlier call of the same round did. It is
read again at the check: a title they have logged or moved since is shown to them again
before anything is saved.
"""

from dataclasses import dataclass, field, replace
from datetime import date

from ai import api_calls, tools
from ai.guide.scene import titles_on
from ai.models import Change
from api.serializers.common import find_item
from api.views.lists import list_payload
from app.models import DiaryEntry
from lists.models import CustomList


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
    # Where they are in a title as a number, and what it counts: 200, "page".
    at: float | None = None
    unit: str = ""
    # The titles a list held, in order, and its card when an undo may take it away.
    titles: list = field(default_factory=list)
    card: dict | None = None
    # What an undo takes back, by name: the title it was about, or the list it made.
    name: str = ""


# What a waiting change keeps of it, to see at the check whether it still stands.
KEPT = ("stars", "hearted", "logs", "status", "progress", "place")


def kept(found):
    """Return what a call found as the turn keeps it until the check, or None."""
    if found is None:
        return None
    return {"day": found.day.isoformat() if found.day else None, **{name: getattr(found, name) for name in KEPT}}


def read(call, user, request, chat):
    """Return what this call finds there before it runs, or None if nothing is."""
    reader = READERS.get(call["tool"])
    if reader is None:
        return None
    try:
        return reader(call["args"], tools.Context(user=user, request=request, chat=chat))
    except (tools.ToolError, api_calls.ApiError):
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
    state = tools.tracking_state(context, tools.show_ref(args))
    facts = tools.tracking_facts(state)
    if not facts:
        return None
    progress = state.get("progress") if isinstance(state.get("progress"), dict) else {}
    return Was(
        status=facts.get("status"),
        stars=facts.get("your_stars"),
        progress=facts.get("progress"),
        at=progress.get("value"),
        unit=progress.get("unit") or "",
    )


def listed(args, context):
    """Return a list as it stands: its titles, and the place this one has if ranked."""
    custom_list = CustomList.objects.filter(pk=tools.read_whole(args, "list_id", required=True, low=1)).first()
    item = find_item(tools.title_ref(args))
    if custom_list is None:
        return None
    titles = titles_on(custom_list.pk)
    ranked = custom_list.is_ranked and item is not None and item.pk in titles
    return Was(titles=titles, place=titles.index(item.pk) + 1 if ranked else None)


def undoing(args, context):
    """Return what an undo takes back, by name, and the list it changes as it stands."""
    call = undone_call(tools.read_whole(args, "change_id", low=1), context.user)
    if call is None:
        return None
    custom_list = CustomList.objects.filter(pk=call["args"].get("list_id")).first()
    item = None if call["tool"] == "create_list" else title_of(call)
    if item is not None:
        name = f"{item.shown_title} ({item.release_year})" if item.release_year else item.shown_title
    else:
        name = custom_list.name if custom_list is not None else ""
    if custom_list is None:
        return Was(name=name)
    card = list_payload(custom_list, context.request, include_preview_items=True)
    return Was(name=name, titles=titles_on(custom_list.pk), card=card)


def title_of(call):
    """Return the title a call is about, as it is stored now, or None."""
    if call["tool"] == "edit_log":
        entry = DiaryEntry.objects.filter(pk=call["args"]["log_id"]).select_related("item").first()
        return entry.item if entry is not None else None
    return find_item(ref_of(call))


def ref_of(call):
    """Return the API's ref of the title, season or episode a call names.

    Progress and status take a show whole: an anime's episode isn't a TV episode.
    """
    return (tools.show_ref if call["tool"] in ("update_progress", "set_status") else tools.title_ref)(call["args"])


def undone_call(change_id, user):
    """Return the saved call that made a change, as its turn keeps it, or None."""
    change = Change.objects.filter(pk=change_id, user=user, turn__isnull=False).select_related("turn").first()
    return next((call for call in change.turn.calls if call.get("change_id") == change.pk), None) if change is not None else None


READERS = {
    "edit_log": edited,
    "log": logged,
    "rate": standing,
    "set_status": standing,
    "update_progress": standing,
    "add_to_list": listed,
    "move_in_list": listed,
    "remove_from_list": listed,
    "undo": undoing,
}
