"""What he says when something goes wrong: first person, lowercase, and what to do next.

Every failure the guide can send the app reads like him texting, never like a system
message: no third person, no codes, and a way forward. ``ALL`` lists them, so a test
holds each one to that.
"""

from ai import model_api

# The model behind him didn't answer, or answered nothing.
LOST = "lost my train of thought. say that again?"
# There is no model to ask: the server has no key, or the key has no credit left.
NO_MODEL = "can't think straight right now. try me again in a bit?"
# A turn went round too many times without finishing.
TANGLED = "got tangled up on that one. try it in smaller steps?"
# A tap on a poster or a word answered a question that is no longer open.
NO_QUESTION = "lost track of that question. ask me again?"
NOT_AN_OPTION = "that wasn't one i showed. tap one of those?"
# The green check was tapped but the change couldn't be saved.
CANT_SAVE = "didn't go through, so nothing's saved. try again?"
# It couldn't be saved just now, and the same card still waits for the check.
TAP_AGAIN = "couldn't save that. tap the check again?"
# The check was tapped twice, or on another phone: it already happened.
SETTLED = "already took care of that one."
# Someone without AI switched on reached him.
SWITCHED_OFF = "i'm switched off. turn me on in settings?"
# A turn that isn't theirs, or is gone.
NOT_FOUND = "can't find that one. try again?"
# What the app sent was wrong in a way a person could fix by trying again.
BAD_MESSAGE = "say that again in fewer words?"
BAD_KIND = "that's not a kind i know. pick another?"
BAD_PICK = "didn't catch your pick. tap it again?"
BAD_PAGE = "lost my place. try again?"
BAD_CHECK = "didn't catch that. tap the check again?"


def for_model(error):
    """Return what he says when the model API failed: lost his thought, or not there."""
    return NO_MODEL if isinstance(error, model_api.NoModelError) else LOST


ALL = (
    LOST,
    NO_MODEL,
    TANGLED,
    NO_QUESTION,
    NOT_AN_OPTION,
    CANT_SAVE,
    TAP_AGAIN,
    SETTLED,
    SWITCHED_OFF,
    NOT_FOUND,
    BAD_MESSAGE,
    BAD_KIND,
    BAD_PICK,
    BAD_PAGE,
    BAD_CHECK,
)
