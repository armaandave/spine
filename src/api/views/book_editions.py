from django.core.exceptions import ValidationError as DjangoValidationError
from rest_framework.exceptions import NotFound, ValidationError
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from api.services import book_editions
from api.views.mixins import MediaExposureMixin
from app import exposure
from app.models import MediaTypes


class _BookView(MediaExposureMixin, APIView):
    """A page only books have."""

    permission_classes = [IsAuthenticated]

    def initial(self, request, *args, **kwargs):
        super().initial(request, *args, **kwargs)
        if kwargs["media_type"] != MediaTypes.BOOK.value:
            message = "Only books have editions."
            raise NotFound(message)


class BookEditionsView(_BookView):
    """List a book's editions, and the copy the viewer holds."""

    def get(self, request, source, media_type, media_id):
        return Response(book_editions.editions(source=source, media_id=media_id, user=request.user))


class BookEditionPreferenceView(_BookView):
    """Save or clear the copy the viewer holds.

    PUT takes ``edition`` ({source, id}), ``custom_pages``, or both, and ``isbn`` for a
    scanned book no provider knows. It replaces the copy held before.
    """

    def put(self, request, source, media_type, media_id):
        try:
            edition = book_editions.save(
                source=source,
                media_id=media_id,
                user=request.user,
                edition=request.data.get("edition"),
                isbn=request.data.get("isbn"),
                custom_pages=request.data.get("custom_pages"),
            )
        except DjangoValidationError as error:
            raise ValidationError({"detail": error.messages[0]}) from error
        return Response(edition)

    def delete(self, request, source, media_type, media_id):
        return Response(book_editions.clear(source=source, media_id=media_id, user=request.user))


class BookScanView(APIView):
    """Find the book and edition a scanned ISBN names, from Search."""

    permission_classes = [IsAuthenticated]

    def get(self, request, isbn):
        exposure.require_media_type(MediaTypes.BOOK.value)
        try:
            return Response(book_editions.find_book(isbn=isbn, user=request.user))
        except DjangoValidationError as error:
            raise ValidationError({"detail": error.messages[0]}) from error


class BookEditionScanView(_BookView):
    """Find the edition a scanned ISBN names, and whether it's of this book."""

    def get(self, request, source, media_type, media_id, isbn):
        try:
            return Response(book_editions.resolve_isbn(source=source, media_id=media_id, isbn=isbn))
        except DjangoValidationError as error:
            raise ValidationError({"detail": error.messages[0]}) from error
