"""What one change saved on a title, so that change alone can be taken back.

"Undo that" after "two more issues" takes those two back and leaves the five from this
morning. So a change from the green check keeps the very saves it made: the steps of a
book, manga, comic or game, or the episodes a show or an anime got. They go back the way
the app's own pages take them back, which gives the place, its day's row and the status
back too. A change from the app's chat or an MCP client keeps what it always has
(status_undo and progress_undo in tools.py).
"""

from dataclasses import dataclass

from django.db.models import Q

from api.exceptions import ProgressRowConflict
from api.services import progress_posts, progress_rows
from app import tv_tracking
from app.models import Anime, AnimeViewing, Episode, Item, MediaTypes
from social.models import ProgressChange

# What a show's and an anime's episodes are kept as, and where the row they're on is.
VIEWINGS = {
    MediaTypes.TV.value: (Episode, "related_season__related_tv"),
    MediaTypes.ANIME.value: (AnimeViewing, "anime"),
}
# Episodes are unticked one by one, as in the app: more than this many take too long.
MOST_EPISODES = 50


class NoWayBackError(Exception):
    """What a change saved can't be taken back; the message says why."""


@dataclass(frozen=True)
class Mark:
    """Where a title stood before a change: its newest step, episode and open read."""

    step: int
    episode: int = 0
    read: int | None = None


def newest(saves):
    """Return the id of the newest of some saves, or 0."""
    return saves.order_by("-pk").values_list("pk", flat=True).first() or 0


def newest_step():
    """Return the id of the newest step there is: a change's own come after it."""
    return newest(ProgressChange.objects.all())


def steps_after(step, user, item):
    """Return the steps of progress and status that a title got after one."""
    return ProgressChange.objects.filter(actor=user, item=item, pk__gt=step)


def viewings(user, item):
    """Return the episodes of a show or an anime they watched, as they're kept."""
    viewing, row = VIEWINGS[item.media_type]
    return viewing.objects.filter(**{f"{row}__user": user, f"{row}__item": item})


def mark(user, item):
    """Return where a title stands, or None when a change can't tell its own saves."""
    if item is None:
        return Mark(newest_step())
    if makes_old_ones(user, item):
        return None
    episode = newest(viewings(user, item)) if item.media_type in VIEWINGS else 0
    return Mark(newest_step(), episode, progress_rows.open_read(user, item))


def makes_old_ones(user, item):
    """Return whether the next change also makes viewings of what they watched before.

    The first change to a show or an anime from before viewings were kept does.
    """
    if item.media_type == MediaTypes.TV.value:
        return tv_tracking._needs_conversion(user, item)
    return item.media_type == MediaTypes.ANIME.value and Anime.objects.filter(user=user, item=item, reconciled_at=None).exists()


def ids(saves):
    """Return the ids of some saves, the newest first."""
    return list(saves.order_by("-pk").values_list("pk", flat=True))


def begun(user, item, marked):
    """Return how to take back the read a change began, or None when it began none."""
    read = progress_rows.open_read(user, item)
    if read in (None, marked.read):
        return None
    return {"item": item.pk, "steps": ids(steps_after(marked.step, user, item)), "read": read}


def moves(user, item, marked):
    """Return how to take a status move out of their activity, after the way back."""
    return {"item": item.pk, "moves": ids(steps_after(marked.step, user, item))}


def made(user, item, marked):
    """Return how to take back what a change saved: a list of one, or of none.

    Raises NoWayBackError when what it saved can't go back.
    """
    if item.media_type in VIEWINGS:
        episodes = ids(viewings(user, item).filter(pk__gt=marked.episode))
        if len(episodes) > MOST_EPISODES:
            raise NoWayBackError(f"That marked {len(episodes)} episodes at once.")
        return [{"item": item.pk, "episodes": episodes}] if episodes else []
    if whole := begun(user, item, marked):
        return [whole]
    numbers = ids(steps_after(marked.step, user, item).exclude(current_progress__kind__in=ProgressChange.NOT_PROGRESS))
    if numbers and progress_rows.open_read(user, item) is None:
        raise NoWayBackError("They aren't in the middle of it.")
    return [{"item": item.pk, "steps": numbers, "read": None}] if numbers else []


def take_back(context, kept, step):
    """Take back what a change saved, as ``made``, ``begun`` or ``moves`` kept it.

    ``step`` is the newest step from before the undo began. Raises ProgressRowConflict
    when something newer stands on what it saved.
    """
    item = Item.objects.get(pk=kept["item"])
    if "moves" in kept:
        own = Q(pk__in=kept["moves"]) | Q(pk__gt=step)
        progress_posts.delete_changes(context.user.pk, ProgressChange.objects.filter(own, actor=context.user, item=item))
    elif "steps" in kept:
        progress_rows.take_back(context.user, item, kept["steps"], read=kept["read"])
    else:
        untick(context, item, kept["episodes"])


def untick(context, item, episodes):
    """Untick the episodes a change ticked; one they unticked themselves is gone."""
    for viewing in viewings(context.user, item).filter(pk__in=episodes).order_by("-pk"):
        path = f"tracking/{item.source}/{item.media_type}/{item.media_id}/actions/untick/"
        if not context.send("POST", path, {**numbers_of(viewing), "viewing_id": viewing.pk}).get("changed"):
            # They have started watching it again: this one is of the time before.
            raise ProgressRowConflict


def numbers_of(viewing):
    """Return an episode's numbers as the API takes them."""
    if isinstance(viewing, AnimeViewing):
        return {"episode_number": viewing.episode_number}
    return {"season_number": viewing.item.season_number, "episode_number": viewing.item.episode_number}
