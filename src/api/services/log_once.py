"""Saves a film, album or book log once per mutation ID, as TVMutation does for TV."""

import hashlib
import json

from django.db import transaction
from rest_framework.exceptions import NotFound

from api.exceptions import MutationReused
from app.models import DiaryMutation

CREATE_LOG = "create_log"


def fingerprint(payload):
    """Return a hash of a validated request, whatever order its fields came in."""
    text = json.dumps(payload, sort_keys=True, default=str)
    return hashlib.sha256(text.encode()).hexdigest()


def replayed_log(user, mutation_id, request):
    """Return the log this mutation ID already saved, or None when it hasn't saved one.

    The same ID on a changed request is refused: the old log isn't what it asked for.
    """
    if mutation_id is None:
        return None
    claim = (
        DiaryMutation.objects.select_related("diary_entry")
        .filter(user=user, operation=CREATE_LOG, mutation_id=mutation_id)
        .first()
    )
    return _original(claim, request) if claim is not None else None


def save_log(user, mutation_id, request, create):
    """Return ``create()``'s log, saved in one transaction with all it changes.

    With a mutation ID the transaction claims it first, so a second request with the
    same ID waits for the first, then gets its log. Without one, each request saves one.
    """
    with transaction.atomic():
        if mutation_id is None:
            return create()
        claim, claimed = DiaryMutation.objects.get_or_create(
            user=user,
            operation=CREATE_LOG,
            mutation_id=mutation_id,
            defaults={"fingerprint": fingerprint(request)},
        )
        if not claimed:
            return _original(claim, request)
        entry = create()
        claim.diary_entry = entry
        claim.save(update_fields=["diary_entry"])
        return entry


def _original(claim, request):
    if claim.fingerprint != fingerprint(request):
        raise MutationReused
    if claim.diary_entry is None:
        # Its log has since been deleted.
        raise NotFound
    return claim.diary_entry
