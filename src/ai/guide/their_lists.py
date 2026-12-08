"""The lists of titles they can change, and which of them their words name.

The model is told which ones those are: "move heat to 1 on rainy days" is then a place
on their list, and a list is never said to be missing because nobody looked.
"""

import re

from django.db.models import Q

from ai.guide import typed
from ai.guide.notes import NAMED as MOST_NAMED
from app.providers.search_rank import normalize_search_text
from lists.models import CustomList

# They ask about all their lists, and nothing else: "how many lists do i have",
# "what's on my lists". Which of them heat is on is for the model.
ALL = re.compile(
    r"^(?:(?:so|ok|okay|hey|wait|and|but) )*"
    r"(?:(?:how many|what|which) lists (?:do i (?:have|own)|have i (?:got|made)|did i make)"
    r"|(?:(?:show|give)(?: me)? |see |count |what are |whats (?:on|in) |what is (?:on|in) )?(?:all )?(?:of )?my lists)"
    r"(?: (?:now|right now|so far|in total|total|in all|altogether|again))*$",
)
# A number beside a list's name: "1 on rainy days", "2nd place in my best of 2025".
PLACE = r"\b{place}(?:st|nd|rd|th)?(?: (?:spot|place|position))? (?:on|in|of)(?: (?:my|the))? {name}\b"
NAMED = "Lists of theirs this message may name: {lists}. A number beside a list's name is a place on it, never stars."
NOT_STARS = "{place} is a place on their list {name} (list_id {list_id}), not stars: they said nothing of stars. "
PUT_THERE = "Use move_in_list, or add_to_list with that position when it isn't on it."
NO_ORDER = "That list isn't ranked, so nothing on it has a place: hold it with answer, and say so plainly."


def changeable(user):
    """Return the lists of titles they can change: theirs, and any they help edit."""
    mine = Q(owner=user) | Q(collaborators=user)
    return CustomList.objects.filter(mine, list_type=CustomList.ListType.MEDIA).distinct()


def named(user, said):
    """Return the lists whose whole name is among their words."""
    words = f" {normalize_search_text(said)} "
    if not words.strip():
        return []
    return [one for one in changeable(user) if (name := normalize_search_text(one.name)) and f" {name} " in words]


def asks_for_all(said):
    """Return whether a message asks about all their lists, and nothing else."""
    return bool(ALL.match(typed.plain(said)))


def told_of_all(rows, people, number):
    """Return what his voice is told of their lists: how many, and the biggest.

    ``rows`` are the lists of titles, the biggest first, ``people`` the ones of people,
    and ``number`` is how many they made of both, as their profile says.
    """
    if not number:
        return "they asked about their lists and have made none yet. say so, and that you can make one if they name it."
    sizes = [f"{row['name']} ({row['titles']} titles)" for row in rows[:MOST_NAMED]]
    sizes += [f"{row['name']} ({row['people']} people)" for row in people[:MOST_NAMED]]
    return f"they asked about their lists. say how many they have, {number}, in your line. the biggest first: {', '.join(sizes)}."


def told(lists):
    """Return the line that tells the model which lists their words name, or None."""
    each = [f"{one.name} (list_id {one.pk}, {'ranked' if one.is_ranked else 'not ranked'})" for one in lists]
    return NAMED.format(lists=", ".join(each)) if each else None


def refuse_place_as_stars(lists, said, args):
    """Return why these stars are a place on a list they named, or None if they aren't.

    The number has to stand beside the list's name, so "heat 4 stars, then put it on
    rainy days" keeps its stars.
    """
    stars, words = float(args.get("stars") or 0), normalize_search_text(said)
    for one in lists if stars and stars.is_integer() else ():
        place = PLACE.format(place=int(stars), name=re.escape(normalize_search_text(one.name)))
        if re.search(place, words):
            why = NOT_STARS.format(place=int(stars), name=one.name, list_id=one.pk)
            return why + (PUT_THERE if one.is_ranked else NO_ORDER)
    return None


def cant_do(custom_list):
    """Return what no reply under a list can ask: stars, or a place if it has none."""
    return re.compile(r"\bstars?\b" if custom_list.is_ranked else r"\bstars?\b|\bmove\b")
