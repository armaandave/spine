"""The card of a change he proposes: what he holds, and which changes it shows whole.

One tap on the green check saves every change of a turn, so every one of them has to be
on the card. The first change decides the card and the others join it when it can show
them too. What is left is proposed after the check (proposals.dry_run).
"""

from dataclasses import dataclass
from functools import cached_property

from ai import tools
from ai.guide import was
from ai.guide.scene import GRID_LIMIT, METER_UNITS, bar_number, show_of
from app.models import MediaTypes
from lists.models import CustomList

# The tools that change a list, and the ones that can make a post.
LIST_TOOLS = ("create_list", "add_to_list", "remove_from_list", "move_in_list")
LOG_TOOLS = ("log", "edit_log")
POST_TOOLS = (*LOG_TOOLS, "update_progress", "set_status")
MAX_POSTS = 3
# What a poster in a grid shows of a log. Its day is in his line, the same for all.
ON_A_POSTER = {"title", "season", "log_id", "date", "stars", "heart", "rewatch"}


@dataclass
class Subject:
    """What one change is about: its title, its list, and the post it makes."""

    outcome: object
    # The title as the change names it: None for a list made, or taken away, whole.
    item: object = None
    list_id: int | None = None
    # The Activity row of the log, or of the day on the title.
    row: object = None

    @cached_property
    def poster(self):
        """The title as a poster shows it: a season's own, an episode's show's."""
        return self.item if self.item.media_type == MediaTypes.SEASON.value else show_of(self.item)


@dataclass
class Card:
    """A card: its kind, what is on it, and the changes it shows whole."""

    kind: str
    subjects: list
    shown: list
    # What is taken back without being on it, by name: the card is what comes instead.
    instead_of: str = ""

    def draw(self, scene, *, draft):
        """Return the view, as it stands before the check (``draft``) or after it."""
        if self.kind == "posts":
            return posts_view(self.subjects, scene, draft=draft)
        if self.kind == "titles":
            return titles_view(self.subjects, scene)
        return list_view(self.subjects, scene, draft=draft)


def fit(outcomes, scene):
    """Return the Card of the first change, with every other that it shows whole.

    One that is taken back with others in its place ("no, the other one") needs no
    picture: the card is what they want instead, and his line names what comes off.
    """
    subjects = subjects_of(outcomes, scene)
    card = best(subjects)
    others = [subject for subject in subjects if subject.outcome.tool != "undo"]
    if len(card.shown) < len(outcomes) and len(others) == len(outcomes) - 1:
        instead = best(others)
        if len(instead.shown) == len(others):
            undone = next(outcome.was for outcome in outcomes if outcome.tool == "undo")
            return Card(instead.kind, instead.subjects, outcomes, undone.name if undone is not None else "")
    return card


def best(subjects):
    """Return the card that shows the most of these changes, the first among them."""
    cards = {"posts": in_posts(subjects), "titles": on_posters(subjects), "list": on_a_list(subjects)}
    kind = max(cards, key=lambda name: len(cards[name]))
    return Card(kind, cards[kind], [subject.outcome for subject in cards[kind]])


def subjects_of(outcomes, scene):
    """Return the Subject of each change, the Activity calculation read once for all."""
    subjects = [subject_of(outcome, scene.user) for outcome in outcomes]
    posts = [subject for subject in subjects if subject.outcome.tool in POST_TOOLS]
    shows = [show_of(subject.item).pk for subject in posts]
    rows = scene.calculation_rows(set(shows)) if posts else []
    for subject, show_id in zip(posts, shows, strict=True):
        subject.row = row_of(subject.outcome, show_id, rows, scene.user)
    return subjects


def subject_of(outcome, user):
    """Return what a change is about: for an undo, what it undoes was about."""
    call = was.undone_call(outcome.args["change_id"], user) if outcome.tool == "undo" else outcome.call
    if call["tool"] == "create_list":
        return Subject(outcome, list_id=call["args"].get("list_id") or outcome.result["list_id"])
    return Subject(outcome, was.title_of(call), list_id=call["args"].get("list_id"))


def row_of(outcome, show_id, rows, user):
    """Return the Activity row of the log or the day a change makes, or None for none.

    A status move only has one when it's a move the feed shows (paused, dropped, picked
    back up) or a start.
    """
    if outcome.tool in LOG_TOOLS:
        return next((row for row in rows if row.log_id == outcome.result["log_id"]), None)
    moved = outcome.tool == "set_status"
    day = tools.read_day(outcome.args, "date", user)
    found = [
        row
        for row in rows
        if row.log_id is None and row.title_id == show_id and row.day == day and (row.moves or row.started or not moved)
    ]
    return max(found, key=lambda row: row.sort_key, default=None)


# Which changes each card shows whole, the first of them among them, or none.


def in_posts(subjects):
    """Return the changes of the first three logs or days: two to one day are a post."""
    if subjects[0].row is None:
        return []
    rows = list(dict.fromkeys(id(subject.row) for subject in subjects if subject.row is not None))[:MAX_POSTS]
    return [subject for subject in subjects if id(subject.row) in rows]


def on_posters(subjects):
    """Return the changes to titles that one line says for all of them."""
    kind, shown, posters = said_once(subjects[0]), [], set()
    for subject in subjects:
        if kind is None or said_once(subject) != kind:
            continue
        known = subject.poster.pk in posters
        # A poster shows one log: another of the same title is not on it.
        if (known and subject.outcome.tool not in LOG_TOOLS) or (not known and len(posters) < GRID_LIMIT):
            posters.add(subject.poster.pk)
            shown.append(subject)
    return shown


def said_once(subject):
    """Return what his line says for every poster of a grid, or None for no poster.

    A change that a poster can't show (an episode, a review) is only alike with itself:
    a card of one title.
    """
    tool, args = subject.outcome.tool, subject.outcome.args
    if subject.list_id is not None:
        return None
    if tool in ("rate", "undo"):
        return (tool,)
    if tool == "set_status":
        return tool, args["status"]
    if tool in LOG_TOOLS and set(args) <= ON_A_POSTER and subject.item.media_type != MediaTypes.EPISODE.value:
        return tool, args.get("date")
    return tool, subject.item.pk


def on_a_list(subjects):
    """Return the changes to the list the first one changes."""
    list_id = subjects[0].list_id
    return [subject for subject in subjects if list_id is not None and subject.list_id == list_id]


# How each card is drawn.


def posts_view(subjects, scene, *, draft):
    """Return one post a log or a day: the feed's item, and where its bar goes."""
    posts = {}
    for subject in subjects:
        posts.setdefault(id(subject.row), []).append(subject)
    return scene.posts_view(
        [
            scene.post(
                scene.feed_items([changes[0].row])[0],
                draft=number if draft else None,
                standing=standing_of([subject.outcome for subject in changes]),
            )
            for number, changes in enumerate(posts.values(), 1)
        ],
    )


def titles_view(subjects, scene):
    """Return the title the changes are about, or a grid of them as they will stand.

    A log's stars are its own, whatever the title had.
    """
    ids = list(dict.fromkeys(subject.poster.pk for subject in subjects))
    if len(ids) == 1:
        return scene.title_view(subjects[0].poster)
    stars = {subject.poster.pk: subject.outcome.result.get("stars") for subject in subjects if subject.outcome.tool in LOG_TOOLS}
    return scene.titles_view(ids, stars=stars)


def list_view(subjects, scene, *, draft):
    """Return a list with what these changes do to it marked, or None once it is gone.

    What a change takes off is drawn where it stands until the check, never after. So
    is a whole list that an undo takes away again.
    """
    before = subjects[0].outcome.was if draft else None
    custom_list = CustomList.objects.filter(pk=subjects[0].list_id).first()
    if custom_list is not None:
        changed = list(dict.fromkeys(subject.item.pk for subject in subjects if subject.item is not None))
        return scene.list_view(custom_list, changed, before.titles if before is not None else ())
    if before is None:
        return None
    return {"kind": "list", "list": before.card, "ringed": [], "removed": [row["ref"]["item_id"] for row in before.card["preview_items"]]}


def standing_of(outcomes):
    """Return where a day's saves moved its bar: unit, before, after and length.

    Several on one day ("two more episodes") are one move: from where the first began
    to where the last one ended.
    """
    saves = [outcome.states for outcome in outcomes if outcome.tool == "update_progress" and len(outcome.states) == 2]
    if not saves:
        return None
    start, end = ((state or {}).get("progress") or {} for state in (saves[0][0], saves[-1][1]))
    unit = METER_UNITS.get(end.get("unit"))
    if unit is None or end.get("value") is None:
        return None
    # A game first saved in percent had hours before: there's no earlier place on that
    # bar.
    begun = start.get("value") or 0 if start.get("unit") == end.get("unit") else 0
    return {
        "unit": unit,
        "from": bar_number(begun),
        "to": bar_number(end["value"]),
        "total": bar_number(end["max"]) if end.get("max") else None,
        "where": None,
    }
