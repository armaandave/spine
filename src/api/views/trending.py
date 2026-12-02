"""Trending: the day's hits of the moment, one list for all (``lists.trending``)."""

from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from api.serializers.common import media_summary_from_item, prime_viewer_state
from lists import trending


class TrendingView(APIView):
    """GET up to 10 of the day's biggest titles, of the types the viewer tracks.

    ``day`` is the newest list's day, null (with no results) before the first one.
    """

    permission_classes = [IsAuthenticated]

    def get(self, request):
        """Return ``{"day", "results": [media summary, ...]}``."""
        items, day = trending.items_for(request.user)
        prime_viewer_state(items, request.user)
        return Response(
            {
                "day": day,
                "results": [media_summary_from_item(item, request=request, user=request.user) for item in items],
            },
        )
