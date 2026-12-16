"""Spine's all-time totals, for Armaan's website: hours, pages and people.

The one endpoint any website may read. It takes no input, reads no cookie or token, and
answers with three numbers, so there is nobody's data in it.

Each person's numbers are the ones their own Stats page shows, cached until they log
something (``api.services.stats_cache``). The sum is saved too and worked out again at
most every ``RECOUNT_SECONDS``, by one request while the rest get the saved one.
"""

from django.contrib.auth import get_user_model
from django.core.cache import cache
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from api.services import stats_cache, stats_time
from api.services.stats_scope import StatsScope
from api.throttling import PublicTotalsRateThrottle
from app.models import MediaTypes

RECOUNT_SECONDS = 15
TOTALS_KEY = "public_totals"
COUNTED_KEY = "public_totals:counted"
# Apple's reviewers' demo account: not a person using Spine.
LEFT_OUT = ("appreview",)


class PublicTotalsView(APIView):
    """GET ``{"hours", "pages", "people"}``, all time and everyone together."""

    authentication_classes = []
    permission_classes = [AllowAny]
    throttle_classes = [PublicTotalsRateThrottle]

    def get(self, _request):
        """Return the saved totals, recounting when they're due."""
        totals = cache.get(TOTALS_KEY)
        if cache.add(COUNTED_KEY, value=True, timeout=RECOUNT_SECONDS) or totals is None:
            totals = count_totals()
            cache.set(TOTALS_KEY, totals, timeout=None)
        # Set here and not in CORS_ALLOWED_ORIGINS, which would open the whole API, with
        # sign-in cookies, to the website.
        headers = {
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": f"public, max-age={RECOUNT_SECONDS}",
        }
        return Response(totals, headers=headers)


def count_totals():
    """Add up everyone with something counted on their Stats page."""
    minutes = pages = people = 0
    for user in get_user_model().objects.filter(is_active=True).exclude(username__in=LEFT_OUT):
        scope = StatsScope(owner=user, viewer=user)
        person = stats_cache.cached(scope, TOTALS_KEY, lambda scope=scope: _person_totals(scope))
        minutes += person["minutes"]
        pages += person["pages"]
        people += person["counted"]
    return {"hours": minutes // 60, "pages": pages, "people": people}


def _person_totals(scope):
    rows = stats_time.time_rows(scope)
    return {
        "minutes": stats_time.hours_total(rows)["minutes"],
        "pages": sum(row.value for row in rows if row.media_type == MediaTypes.BOOK.value),
        "counted": bool(rows),
    }
