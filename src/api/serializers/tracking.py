from decimal import Decimal

from django.core.exceptions import ValidationError as DjangoValidationError
from rest_framework import serializers

from app import single_weight
from app.anime_tracking import MAX_EPISODE
from app.models import Status
from social.models import ProgressChange


class GameIntegerField(serializers.IntegerField):
    """Reject booleans and fractional values before integer coercion."""

    def to_internal_value(self, data):
        if isinstance(data, (bool, float)) or "." in str(data):
            self.fail("invalid")
        return super().to_internal_value(data)


class GamePercentageField(serializers.DecimalField):
    """Accept a percentage from 0 to 100, whole or with up to two decimals (GM-105)."""

    def __init__(self, **kwargs):
        """Fix the field's range and precision."""
        super().__init__(max_digits=5, decimal_places=2, min_value=Decimal(0), max_value=Decimal(100), **kwargs)


class TrackingWriteSerializer(serializers.Serializer):
    """Validate generic tracking writes."""

    status = serializers.ChoiceField(choices=Status.values, required=False)
    rating = serializers.DecimalField(
        max_digits=3,
        decimal_places=1,
        min_value=Decimal(0),
        max_value=Decimal(10),
        required=False,
        allow_null=True,
    )
    progress = serializers.IntegerField(min_value=0, required=False)
    progressed_on = serializers.DateField(required=False)
    total_minutes = GameIntegerField(min_value=0, max_value=2147483647, required=False, allow_null=True)
    percentage = GamePercentageField(required=False, allow_null=True)
    start_date = serializers.DateTimeField(required=False, allow_null=True)
    end_date = serializers.DateTimeField(required=False, allow_null=True)
    notes = serializers.CharField(required=False, allow_blank=True)
    season_number = serializers.IntegerField(required=False, allow_null=True)
    mutation_id = serializers.UUIDField(required=False, allow_null=True)


TV_RATING_MESSAGE = "Rating must be a whole number from 1 to 10."
TV_RATING_MIN = 1
TV_RATING_MAX = 10


def validate_tv_rating(value):
    """Return a TV rating as a whole number 1-10, or None to clear it (TV-504).

    Without ``X-Spine-Rating-Scale: stars`` TV keeps the doubled 0-10 wire scale, so new
    writes accept only the ten half-star values: whole numbers 1 to 10. With it they
    send 0.5-5 stars, stored doubled.
    """
    if value is None:
        return None
    if single_weight.REQUEST_STARS.get() and not isinstance(value, bool):
        try:
            value = single_weight.rating_from_wire(value)
        except DjangoValidationError as error:
            raise serializers.ValidationError(error.messages[0]) from error
        if value is None:
            return None
    if isinstance(value, bool):
        raise serializers.ValidationError(TV_RATING_MESSAGE)
    try:
        rating = Decimal(str(value))
    except (ArithmeticError, TypeError, ValueError) as error:
        raise serializers.ValidationError(TV_RATING_MESSAGE) from error
    if not rating.is_finite() or rating != rating.to_integral_value():
        raise serializers.ValidationError(TV_RATING_MESSAGE)
    if not TV_RATING_MIN <= rating <= TV_RATING_MAX:
        raise serializers.ValidationError(TV_RATING_MESSAGE)
    return int(rating)


class TVRatingField(serializers.Field):
    """A TV rating on the 0-10 wire scale: a whole number 1-10, or null (TV-504)."""

    def __init__(self, **kwargs):
        """Allow null, which clears the stars."""
        kwargs.setdefault("allow_null", True)
        super().__init__(**kwargs)

    def to_internal_value(self, data):
        return validate_tv_rating(data)

    def to_representation(self, value):
        return value


class TVEpisodeCoordinateSerializer(serializers.Serializer):
    """One episode's season and episode numbers (plan 2.3.5, `from` and `to`)."""

    season_number = GameIntegerField(min_value=0)
    episode_number = GameIntegerField(min_value=0)


class TVActionSerializer(serializers.Serializer):
    """The body of POST tracking/{source}/tv/{id}/actions/{action}/ (plan 2.3.7).

    Every key is optional unless the action needs it; the view checks what each action
    needs. `from` is a Python keyword, so it is declared in get_fields().
    """

    season_number = GameIntegerField(min_value=0, required=False, allow_null=True)
    episode_number = GameIntegerField(min_value=0, required=False, allow_null=True)
    viewing_id = GameIntegerField(min_value=1, required=False, allow_null=True)
    mutation_id = serializers.UUIDField(required=False, allow_null=True)
    expected_version = GameIntegerField(
        min_value=0,
        max_value=9223372036854775807,
        required=False,
        allow_null=True,
    )
    confirm = serializers.BooleanField(required=False, default=False)
    to = TVEpisodeCoordinateSerializer(required=False, allow_null=True)
    offer_season_number = GameIntegerField(min_value=0, required=False, allow_null=True)
    rating = TVRatingField(required=False)
    # The season or episode page the action came from, so `tv` carries that page's
    # state and composer (TV-404). Absent from the show page, Home and Profile.
    page_season_number = GameIntegerField(min_value=0, required=False, allow_null=True)
    page_episode_number = GameIntegerField(min_value=0, required=False, allow_null=True)

    def get_fields(self):
        fields = super().get_fields()
        fields["from"] = TVEpisodeCoordinateSerializer(required=False, allow_null=True)
        return fields


class AnimeEpisodeSerializer(serializers.Serializer):
    """One end of the range an earlier-episodes Yes names (TV-107)."""

    episode_number = GameIntegerField(min_value=1, max_value=MAX_EPISODE)


class AnimeActionSerializer(serializers.Serializer):
    """The body of POST tracking/{source}/anime/{id}/actions/{action}/.

    TV's, with no season. Every key is optional unless the action needs it; `from` is a
    Python keyword, so it is declared in get_fields().
    """

    episode_number = GameIntegerField(min_value=1, max_value=MAX_EPISODE, required=False, allow_null=True)
    viewing_id = GameIntegerField(min_value=1, required=False, allow_null=True)
    mutation_id = serializers.UUIDField(required=False, allow_null=True)
    expected_version = GameIntegerField(
        min_value=0,
        max_value=9223372036854775807,
        required=False,
        allow_null=True,
    )
    confirm = serializers.BooleanField(required=False, default=False)
    to = AnimeEpisodeSerializer(required=False, allow_null=True)
    offer_log = serializers.BooleanField(required=False, default=False)
    rating = TVRatingField(required=False)

    def get_fields(self):
        fields = super().get_fields()
        fields["from"] = AnimeEpisodeSerializer(required=False, allow_null=True)
        return fields


class ConsumeSerializer(serializers.Serializer):
    """Validate consume action payloads."""

    consumed_at = serializers.DateTimeField(required=False, allow_null=True)
    create_diary_entry = serializers.BooleanField(required=False, default=False)


class EpisodeWatchSerializer(serializers.Serializer):
    """Validate watched episode payloads."""

    watched_at = serializers.DateTimeField(required=False, allow_null=True)


class ProgressNoteFields(serializers.Serializer):
    """What a person writes with a progress save, and whether it spoils (AC-11)."""

    note = serializers.CharField(required=False, allow_blank=True, default="", max_length=ProgressChange.NOTE_LENGTH)
    contains_spoilers = serializers.BooleanField(required=False, default=False)

    def validate(self, attrs):
        """Drop a spoiler mark with nothing written to hide."""
        attrs = super().validate(attrs)
        if "note" in attrs and not attrs["note"]:
            attrs["contains_spoilers"] = False
        return attrs


class PlaceOrNoteFields(ProgressNoteFields):
    """A save of a book's, manga's or comic's place, a note, or both."""

    def validate(self, attrs):
        """Refuse a save with neither. A note alone leaves the place as it is."""
        attrs = super().validate(attrs)
        if attrs.get("value") is None and not attrs["note"]:
            raise serializers.ValidationError({"value": "This field is required."})
        return attrs


class BookProgressSerializer(PlaceOrNoteFields):
    """Validate book progress payloads."""

    progress_type = serializers.ChoiceField(choices=["pages", "percentage"])
    value = serializers.DecimalField(max_digits=8, decimal_places=2, min_value=Decimal(0), required=False)
    notes = serializers.CharField(required=False, allow_blank=True)
    progressed_on = serializers.DateField(required=False)


class BookActionSerializer(serializers.Serializer):
    """Validate an idempotent book journey/status action."""

    mutation_id = serializers.UUIDField(required=False, allow_null=True)
    start_date = serializers.DateField(required=False, allow_null=True)
    end_date = serializers.DateField(required=False, allow_null=True)


class BookJourneyWriteSerializer(serializers.Serializer):
    """Validate editable book journey dates."""

    start_date = serializers.DateField(required=False, allow_null=True)
    end_date = serializers.DateField(required=False, allow_null=True)


class BookCompletionSerializer(serializers.Serializer):
    """Validate the atomic book completion composer payload."""

    journey_id = serializers.IntegerField(required=False, allow_null=True, min_value=1)
    completion_date = serializers.DateField()
    rating = serializers.DecimalField(
        max_digits=2,
        decimal_places=1,
        min_value=Decimal("0.5"),
        max_value=Decimal("5.0"),
        required=False,
        allow_null=True,
    )
    review = serializers.CharField(required=False, allow_blank=True, default="")
    review_title = serializers.CharField(required=False, allow_blank=True, default="")
    liked = serializers.BooleanField(required=False, default=False)
    is_rewatch = serializers.BooleanField(required=False, default=False)
    contains_spoilers = serializers.BooleanField(required=False, default=False)
    tags = serializers.ListField(
        child=serializers.CharField(allow_blank=False),
        required=False,
        default=list,
    )
    mutation_id = serializers.UUIDField()

    def validate_rating(self, value):
        """Accept only the shared ten half-star values."""
        if value is not None and value * 2 != (value * 2).to_integral_value():
            raise serializers.ValidationError(
                "Rating must be a half-star value from 0.5 to 5.0.",
            )
        return value




class SeriesProgressSerializer(PlaceOrNoteFields):
    """Validate a manga's or comic's number: a whole count (MC-001, MC-002)."""

    value = GameIntegerField(min_value=0, max_value=2147483647, required=False)
    progressed_on = serializers.DateField(required=False)
    mutation_id = serializers.UUIDField(required=False)


class SeriesCompletionSerializer(BookCompletionSerializer):
    """Validate a manga's or comic's log, which keeps its own visibility (AC-5)."""

    visibility = serializers.ChoiceField(
        choices=["public", "followers", "private"],
        required=False,
        default="public",
    )
    # The optional number on a log with no total (MC-102).
    place = GameIntegerField(min_value=0, max_value=2147483647, required=False, allow_null=True)
    # Left out, it is derived from the reads before it (BK-400, MC-200).
    is_rewatch = serializers.BooleanField(required=False)


class GameProgressSerializer(ProgressNoteFields):
    """Validate and expose canonical game playthrough state."""

    playthrough_id = serializers.IntegerField(required=False, min_value=1)
    progressed_on = serializers.DateField(required=False)
    total_minutes = GameIntegerField(required=False, allow_null=True, min_value=0, max_value=2147483647)
    percentage = GamePercentageField(required=False, allow_null=True)


class GamePlaythroughSerializer(GameProgressSerializer):
    """Validate and expose canonical game playthrough state."""

    start_date = serializers.DateField(required=False, allow_null=True)
    end_date = serializers.DateField(required=False, allow_null=True)


class GameCompletionSerializer(GameProgressSerializer):
    """Validate and expose canonical game playthrough state."""

    progressed_on = None
    # A log has a review, not a note.
    note = None
    completion_date = serializers.DateField()
    start_date = serializers.DateField(required=False, allow_null=True)
    rating = serializers.DecimalField(max_digits=2, decimal_places=1, min_value=Decimal("0.5"), max_value=Decimal("5.0"), required=False, allow_null=True)
    liked = serializers.BooleanField(required=False)
    is_rewatch = serializers.BooleanField(required=False)
    review = serializers.CharField(required=False, allow_blank=True)
    review_title = serializers.CharField(required=False, allow_blank=True, max_length=255)
    contains_spoilers = serializers.BooleanField(required=False)
    tags = serializers.ListField(child=serializers.CharField(max_length=100), required=False)
    mutation_id = serializers.UUIDField()
