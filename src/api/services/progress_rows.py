"""Fixing a save and taking one back (docs/activity-contract.md, AC-9).

A book, manga, comic or game keeps one change row per save, so a progress row can be
fixed or deleted from its own page. TV and anime rows have none: unticking fixes TV
(decision 52).

- **Delete** is for the newest row on a title only. It removes that day's saves and puts
  the place back to where it was before them. The day's start and status moves stay:
  they are facts about the read. A row with a start the same day stays as "Started
  reading".
- **Fix** is for an older row. Saves are read in the order they were made and the fold
  uses each save's own number, so fixing 120 to 110 between 100 and 200 reads 100, 10,
  90 and the place stays 200: the save is rewritten in place, and the next save's
  "from" with it. The number stays between the saves either side (decision 58).
- **Edit on the newest row** has no route of its own: the app saves the number again
  with the row's date. A drop comes off the newest amounts first, which is that row.
- **A note** (AC-11) makes its save a row of its own, so each of the above is about that
  one save. Its newest row is fixed in place like an older one, because saving again
  would make a second row; its words can be changed or taken away whatever became of the
  read.
- **Take back** is the AI's undo: what one change of its own saved, and nothing else.
  The day's other saves stay, and a read the change began goes with it.

All are for a read that is still going (reading or paused). A finished read's pages
belong to its log, and a stopped read's rows are fixed by reading on.
"""

from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal, InvalidOperation

from django.db import transaction
from rest_framework.exceptions import ValidationError

from api.exceptions import ProgressRowConflict
from api.services import activity_rows, progress_posts, stats_cache
from app import book_tracking, game_tracking, series_tracking, user_calendar
from app.models import (
    Book,
    BookSession,
    Comic,
    Game,
    GameSession,
    Manga,
    MediaTypes,
    Status,
)
from social.models import ProgressChange, SocialAuditLog

OPEN = (Status.IN_PROGRESS.value, Status.PAUSED.value)
TOUCH = ProgressChange.TOUCH
# The kinds of change that are a number, by type.
COUNTS = {
    MediaTypes.BOOK.value: ("pages", "percentage"),
    MediaTypes.MANGA.value: ("count",),
    MediaTypes.COMIC.value: ("count",),
    MediaTypes.GAME.value: ("minutes", "percentage"),
}
# What a change's journey is called in its snapshot.
CONTAINER_KEY = {
    MediaTypes.BOOK.value: "journey_id",
    MediaTypes.MANGA.value: "journey_id",
    MediaTypes.COMIC.value: "journey_id",
    MediaTypes.GAME.value: "playthrough_id",
}
# How a read is deleted with all it saved: what it replaced comes back.
DELETE_READ = {
    MediaTypes.BOOK.value: book_tracking.delete_journey,
    MediaTypes.MANGA.value: series_tracking.delete_journey,
    MediaTypes.COMIC.value: series_tracking.delete_journey,
    MediaTypes.GAME.value: game_tracking.delete_playthrough,
}
WHOLE = ("pages", "count", "minutes")
SERIES = {MediaTypes.MANGA.value: Manga, MediaTypes.COMIC.value: Comic}
MESSAGES = {
    "unavailable": "This row can't be edited or deleted.",
    "no_note": "This row has no note.",
    "newest": "The newest row is fixed by saving its number again with its date.",
    "past_length": "The number can't be past the title's length.",
    "out_of_range": "The number has to stay between the saves either side of this one.",
}


class ProgressRowUnavailableError(ValidationError):
    """The row has no saves to fix or delete: TV, anime, or a read that ended."""

    default_detail = MESSAGES["unavailable"]


def supports(item):
    """Whether this type's saves are change rows a row can be fixed from."""
    return item.media_type in COUNTS


def _kind(change):
    return change.current_progress.get("kind")


def _number(snapshot):
    """Return a snapshot's number, or None."""
    return activity_rows.saved_number(snapshot.get("value"))


def _plain(value):
    """Return a Decimal as a JSON number: 65, or 42.5."""
    return int(value) if value == value.to_integral_value() else float(value)


@dataclass
class Plan:
    """One person's saves on a title's open read, and what a day of them can be."""

    owner: object
    item: object
    tracking: object
    container: object
    changes: list
    day: date
    zone: object
    on_day: list = field(default_factory=list)
    kind: str = ""
    last: object = None
    track: list = field(default_factory=list)
    # The save with a note this row is (AC-11), or None for the day's own.
    note_id: int | None = None

    @property
    def counted(self):
        """The day's saves that are a number: a retype of the same number is not."""
        return [change for change in self.on_day if _kind(change) != TOUCH]

    @property
    def deletable(self):
        """Whether the day's saves are the newest the read has: no number saved since.

        A retype of the same number is not a row, so one made later doesn't count.
        """
        numbers = [change for change in self.changes if _kind(change) != TOUCH]
        return numbers[len(numbers) - len(self.counted) :] == self.counted

    @property
    def touches_after(self):
        """The wordless retypes of a same number made after the day's last save."""
        newest = max(change.pk for change in self.on_day)
        return [
            change for change in self.changes if _kind(change) == TOUCH and change.pk > newest and not change.note
        ]

    @property
    def title_key(self):
        return progress_posts._title_key(self.item)

    def edit(self):
        """Describe how this row can be fixed, or None.

        `mode` is "save" on the newest row (save the number again with `date`, from the
        normal sheet) and "number" on an older one (PATCH). A "number" is held between
        `min` and `max`, the saves either side. The newest row with a note is a "number"
        too, with no save after it to stay under.
        """
        last = self.last
        if _kind(last) != self.kind or last.previous_progress.get("kind") != self.kind:
            return None
        base = {
            "value": _plain(_number(last.current_progress)),
            "unit": last.current_progress.get("unit"),
            "kind": self.kind,
            "date": self.day.isoformat(),
        }
        later = [change for change in self.track if change.pk > last.pk]
        if not later:
            mode = "save" if self.note_id is None else "number"
            return {**base, "mode": mode, "min": None, "max": self._limit()}
        following = later[0]
        if _kind(following) != self.kind or following.previous_progress.get("kind") != self.kind:
            return None
        # The next save made must also be the next day in date order, or the fix would
        # move pages onto a row the owner never edited. A note and the day's silent
        # saves are rows of one day (AC-11), so the next save can be on this day too.
        next_day = activity_rows.saved_day(following, self.zone)
        later_days = [
            day for day in (activity_rows.saved_day(change, self.zone) for change in self.track) if day > self.day
        ]
        if next_day != self.day and (not later_days or next_day != min(later_days)):
            return None
        same = [change for change in self.counted if _kind(change) == self.kind]
        positions = [self.track.index(change) for change in same]
        contiguous = positions == list(range(positions[0], positions[0] + len(positions)))
        first = same[0] if contiguous and same[0].previous_progress.get("kind") == self.kind else last
        return {
            **base,
            "mode": "number",
            "min": _plain(_number(first.previous_progress)),
            "max": _plain(_number(following.current_progress)),
        }

    def following(self):
        """Return the next save in the number's track: its "from" moves with it."""
        return next((change for change in self.track if change.pk > self.last.pk), None)

    def _limit(self):
        """Return the most the newest row's number can be, if the title has a length."""
        if self.kind == "percentage":
            return 100
        if self.kind == "pages":
            return self.tracking.total_pages or None
        if self.kind == "count":
            return series_tracking.total(self.item)
        return None


def _tracking(owner, item, *, lock):
    if item.media_type == MediaTypes.BOOK.value:
        model = Book
    elif item.media_type == MediaTypes.GAME.value:
        model = Game
    else:
        model = SERIES[item.media_type]
    rows = model.objects.select_for_update() if lock else model.objects
    return rows.select_related("item").filter(user=owner, item=item).first()


def _open_container(item, tracking):
    if item.media_type == MediaTypes.BOOK.value:
        rows = BookSession.objects.filter(related_book=tracking)
    elif item.media_type == MediaTypes.GAME.value:
        rows = GameSession.objects.filter(related_game=tracking)
    else:
        rows = tracking.attempts.all()
    return rows.filter(status__in=OPEN).order_by("-id").first()


def open_read(owner, item):
    """Return the id of the read a title is on, reading or paused, or None."""
    tracking = _tracking(owner, item, lock=False) if supports(item) else None
    container = _open_container(item, tracking) if tracking else None
    return container.pk if container else None


def inspect(owner, item, day, *, unit=None, lock=False, note_id=None):
    """Return the Plan for a person's day on a title, or None if it has no saves to fix.

    `unit` picks which number a game's day edits when it saved both. `note_id` picks one
    save with a note, a row apart from the rest of its day.
    """
    if not supports(item):
        return None
    tracking = _tracking(owner, item, lock=lock)
    container = _open_container(item, tracking) if tracking else None
    if container is None:
        return None
    key = f"current_progress__{CONTAINER_KEY[item.media_type]}"
    kinds = (*COUNTS[item.media_type], TOUCH)
    changes = [
        change
        for change in ProgressChange.objects.filter(actor=owner, item=item, **{key: container.pk}).order_by("id")
        # A log's own change belongs to the log's row (GM-219).
        if _kind(change) in kinds and "log_id" not in change.current_progress
    ]
    zone = user_calendar.calendar_tz(owner)
    noted = {change.pk for change in changes if change.note}
    on_day = [
        change
        for change in changes
        if activity_rows.saved_day(change, zone) == day and activity_rows.note_id_of(change, noted) == note_id
    ]
    plan = Plan(owner, item, tracking, container, changes, day, zone, on_day, note_id=note_id)
    counted = plan.counted
    if not counted:
        return None
    if unit is not None:
        counted = [change for change in counted if change.current_progress.get("unit") == unit]
        if not counted:
            return None
        plan.kind = _kind(counted[-1])
    elif item.media_type == MediaTypes.GAME.value:
        # Time played tells a day that moved both, as the row does.
        plan.kind = "minutes" if any(_kind(change) == "minutes" for change in counted) else "percentage"
    else:
        plan.kind = _kind(counted[-1])
    plan.last = [change for change in counted if _kind(change) == plan.kind][-1]
    if item.media_type == MediaTypes.GAME.value:
        plan.track = [change for change in changes if _kind(change) == plan.kind]
    else:
        plan.track = [change for change in changes if _kind(change) != TOUCH]
    return plan


def viewer_fields(viewer, owner, item, day, note_id=None):
    """Return what a post page tells the person who may fix or delete it, else {}.

    The owner can fix or delete; an admin can delete anyone's. The app holds no rule of
    its own: it shows what these say. A note's words are its owner's to change for good.
    """
    is_owner = viewer.pk == owner.pk
    if not (is_owner or viewer.is_staff):
        return {}
    plan = inspect(owner, item, day, note_id=note_id)
    edit = plan.edit() if plan and is_owner else None
    return {
        "can_edit": edit is not None,
        "can_delete": bool(plan and plan.deletable),
        "edit": edit,
        "can_edit_note": is_owner and note_id is not None,
        "can_delete_note": note_id is not None,
    }


# Delete


@transaction.atomic
def delete(owner, item, day, *, by, note_id=None):
    """Take back the newest row: its saves go and the place goes back (decision 52).

    Raises ProgressRowUnavailableError for a row with nothing to take back, and a 409
    when it isn't the newest any more, because another device saved since the page
    loaded.
    """
    plan = inspect(owner, item, day, lock=True, note_id=note_id)
    if plan is None:
        raise ProgressRowUnavailableError
    if not plan.deletable:
        raise ProgressRowConflict
    _remove(plan)
    if by.pk != owner.pk:
        SocialAuditLog.objects.create(
            actor=by,
            action="progress_delete",
            target_user=owner,
            target_type="progress_day",
            target_id=plan.on_day[0].pk,
            metadata={"title_key": plan.title_key, "day": day.isoformat(), "item_id": item.pk},
        )


def _remove(plan):
    """Put the place back to before the plan's saves, then delete them."""
    _restore_place(plan)
    gone = [change.pk for change in plan.on_day + plan.touches_after]
    progress_posts.delete_changes(plan.owner.pk, ProgressChange.objects.filter(pk__in=gone))
    stats_cache.bump_user(plan.owner)


@transaction.atomic
def take_back(owner, item, saves, *, read=None):
    """Take back what one change did to a title: the saves it made, by their ids.

    With `read`, the read the change began goes too, and the title stands where it stood
    before it. Raises a 409 once anything was saved on the read since, or it has ended.
    """
    if read is not None:
        _delete_read(owner, item, saves, read)
        return
    first = ProgressChange.objects.filter(actor=owner, item=item, pk__in=saves).first()
    day = activity_rows.saved_day(first, user_calendar.calendar_tz(owner)) if first else None
    plan = inspect(owner, item, day, lock=True) if first else None
    if plan is not None:
        plan.on_day = [change for change in plan.on_day if change.pk in saves]
    if plan is None or len(plan.on_day) != len(saves) or not plan.deletable:
        raise ProgressRowConflict
    _remove(plan)


def _delete_read(owner, item, saves, read):
    """Delete a read that holds these saves and no others, as its own page does."""
    _tracking(owner, item, lock=True)
    key = f"current_progress__{CONTAINER_KEY[item.media_type]}"
    if ProgressChange.objects.filter(actor=owner, item=item, **{key: read}).exclude(pk__in=saves).exists():
        raise ProgressRowConflict
    try:
        DELETE_READ[item.media_type](owner, item, read)
    except book_tracking.BookTrackingConflict as error:
        # Its log holds it now.
        raise ProgressRowConflict from error


def _earliest(changes, kind):
    return next((change for change in changes if _kind(change) == kind), None)


def _latest_day(plan, remaining, kind=None):
    """Return the newest day among the saves left, or None."""
    days = [
        activity_rows.saved_day(change, plan.zone)
        for change in remaining
        if kind is None or _kind(change) == kind
    ]
    return max(days, default=None)


def _restore_place(plan):
    """Put the read back to where it stood before the day's saves."""
    remaining = [change for change in plan.changes if change not in plan.on_day and _kind(change) != TOUCH]
    first = plan.counted[0]
    item = plan.item
    if item.media_type == MediaTypes.BOOK.value:
        _restore_book(plan, first, remaining)
    elif item.media_type == MediaTypes.GAME.value:
        _restore_game(plan, remaining)
    else:
        _restore_series(plan, first, remaining)


def _restore_book(plan, first, remaining):
    session, book = plan.container, plan.tracking
    previous = first.previous_progress
    value = _number(previous) or Decimal(0)
    total = book.total_pages
    if not remaining and value == 0:
        session.pages_read = None
        session.percentage_read = None
    elif previous.get("kind") == "pages":
        session.pages_read = int(value)
        session.percentage_read = Decimal(session.pages_read * 100) / Decimal(total) if total else None
        before = remaining[-1].current_progress if remaining else {}
        typed = activity_rows.typed_percent(before)
        if typed is not None and _number(before) == value:
            # Back to a save typed in percent: that percent, not its page's.
            session.percentage_read = typed
            if total:
                session.pages_read = round(float(typed / 100 * total))
    else:
        session.percentage_read = value
        session.pages_read = round(float(value / 100 * total)) if total else None
    session.progressed_on = _latest_day(plan, remaining)
    session.save(update_fields=["pages_read", "percentage_read", "progressed_on"])
    book_tracking._set_book_from_session(book, session)


def _restore_series(plan, first, remaining):
    attempt, row = plan.container, plan.tracking
    attempt.place = int(_number(first.previous_progress) or 0)
    attempt.progressed_on = _latest_day(plan, remaining)
    total = series_tracking.total(plan.item)
    if attempt.log_offered and attempt.place != total:
        # Reaching the total again opens the log screen again (MC-101).
        attempt.log_offered = False
        attempt.log_offer_mutation_id = None
    attempt.save(update_fields=["place", "progressed_on", "log_offered", "log_offer_mutation_id"])
    with series_tracking._unrecorded(row):
        series_tracking._set_row_from_attempt(row, attempt)


def _restore_game(plan, remaining):
    session, game = plan.container, plan.tracking
    for kind in ("minutes", "percentage"):
        first = _earliest(plan.counted, kind)
        if first is None:
            continue
        left = [change for change in remaining if _kind(change) == kind]
        value = _number(first.previous_progress) or Decimal(0)
        # Nothing saved is unknown, not 0 (GM-100).
        restored = None if not left and value == 0 else value
        if kind == "minutes":
            session.total_minutes = None if restored is None else int(restored)
            session.minutes_updated_on = _latest_day(plan, left)
        else:
            session.set_completion(restored)
            session.percentage_updated_on = _latest_day(plan, left)
    days = [activity_rows.saved_day(change, plan.zone) for change in remaining]
    session.first_progress_on = min(days, default=None)
    session.save()
    game_tracking._sync_state(game)


# Fix


@transaction.atomic
def fix(owner, item, day, value, *, unit=None, note_id=None):
    """Rewrite an older row's last save of the day, and the next one's "from".

    The newest row with a note has no next one: the read's place moves instead.
    """
    plan = inspect(owner, item, day, unit=unit, lock=True, note_id=note_id)
    edit = plan.edit() if plan else None
    if edit is None:
        raise ProgressRowUnavailableError
    if edit["mode"] == "save":
        raise ValidationError(MESSAGES["newest"])
    number = _parse(value, plan.kind)
    low, high = (edit[end] if edit[end] is None else Decimal(str(edit[end])) for end in ("min", "max"))
    if low is not None and high is not None and not low <= number <= high:
        message = f"{MESSAGES['out_of_range']} It can be {edit['min']} to {edit['max']}."
        raise ValidationError(message)
    if number < 0 or (high is not None and number > high):
        raise ValidationError(MESSAGES["past_length"])
    following = plan.following()
    written = _plain(number)
    # The fix is typed in the save's own unit, so a percent typed beside its page goes.
    saved = {key: value for key, value in plan.last.current_progress.items() if key != "percentage_exact"}
    plan.last.current_progress = {**saved, "value": written}
    plan.last.save(update_fields=["current_progress"])
    days = {day}
    if following is None:
        _stand_at(plan, number)
    else:
        following.previous_progress = {**following.previous_progress, "value": written}
        following.save(update_fields=["previous_progress"])
        days.add(activity_rows.saved_day(following, plan.zone))
    # A fix to the number either side empties a day: its likes and comments go with it.
    progress_posts.drop_empty_posts(owner.pk, plan.title_key, days)
    stats_cache.bump_user(owner)


def _stand_at(plan, number):
    """Put the read at the newest save's fixed number."""
    read, tracking = plan.container, plan.tracking
    if plan.item.media_type == MediaTypes.BOOK.value:
        total = tracking.total_pages
        if plan.kind == "pages":
            read.pages_read = int(number)
            read.percentage_read = number * 100 / Decimal(total) if total else None
        else:
            read.percentage_read = number
            read.pages_read = round(float(number / 100 * total)) if total else None
        read.save(update_fields=["pages_read", "percentage_read"])
        book_tracking._set_book_from_session(tracking, read)
    elif plan.item.media_type == MediaTypes.GAME.value:
        if plan.kind == "minutes":
            read.total_minutes = int(number)
        else:
            read.set_completion(number)
        read.save()
        game_tracking._sync_state(tracking)
    else:
        read.place = int(number)
        read.save(update_fields=["place"])
        with series_tracking._unrecorded(tracking):
            series_tracking._set_row_from_attempt(tracking, read)


# Notes


@transaction.atomic
def write_note(owner, note_id, words, *, by):
    """Change a note's words or its spoiler mark; no words take the note away (AC-11).

    The save stays, and joins its day's row again. The note's likes and comments were on
    what it said, so they go with it.
    """
    change = ProgressChange.objects.select_for_update().filter(pk=note_id, actor=owner).first()
    if change is None:
        raise ValidationError(MESSAGES["no_note"])
    change.note = words.get("note", change.note)
    change.contains_spoilers = bool(change.note) and words.get("contains_spoilers", change.contains_spoilers)
    change.save(update_fields=["note", "contains_spoilers"])
    if change.note:
        return
    progress_posts.drop_note_posts([change.pk])
    if by.pk != owner.pk:
        SocialAuditLog.objects.create(
            actor=by,
            action="progress_note_delete",
            target_user=owner,
            target_type="progress_change",
            target_id=change.pk,
            metadata={"item_id": change.item_id},
        )


def _parse(value, kind):
    """Return a sent number in the units of the save, or raise a 400."""
    try:
        number = Decimal(str(value))
    except (InvalidOperation, TypeError, ValueError) as error:
        raise ValidationError({"value": "Enter a number."}) from error
    if not number.is_finite() or number < 0:
        raise ValidationError({"value": "Enter a number that isn't negative."})
    if kind in WHOLE and number != number.to_integral_value():
        raise ValidationError({"value": "Enter a whole number."})
    if kind == "percentage" and (number > 100 or number != number.quantize(Decimal("0.01"))):
        raise ValidationError({"value": "Enter a percent from 0 to 100, with up to two decimals."})
    return number
