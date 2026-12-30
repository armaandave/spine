from rest_framework import serializers

from app.models import Sources, Status


class ImportSerializer(serializers.Serializer):
    """Validate mobile import requests."""

    mode = serializers.ChoiceField(choices=["new", "overwrite"])
    username = serializers.CharField(required=False, allow_blank=True)
    file = serializers.FileField(required=False)
    # The same for every retry of one upload; installed builds from before it send none.
    upload_id = serializers.UUIDField(required=False)
    # Goodreads only: each custom shelf's status, as {"romance": "Completed"}.
    shelf_statuses = serializers.JSONField(required=False)

    def validate_shelf_statuses(self, value):
        """Accept only a status the library has, for each shelf."""
        if not isinstance(value, dict) or any(status not in Status.values for status in value.values()):
            raise serializers.ValidationError("Choose a library status for each shelf.")
        return value

    def validate(self, attrs):
        """Validate source-specific required fields."""
        source = self.context.get("source")
        if source == "letterboxd" and "file" not in attrs:
            raise serializers.ValidationError({"file": "A Letterboxd ZIP file is required."})
        if source == "storygraph" and "file" not in attrs:
            raise serializers.ValidationError({"file": "A StoryGraph CSV file is required."})
        if source == "margins" and "file" not in attrs:
            raise serializers.ValidationError({"file": "A Margins CSV file is required."})
        if source == "goodreads" and "file" not in attrs:
            raise serializers.ValidationError({"file": "A Goodreads CSV file is required."})
        if source == "mal_export" and "file" not in attrs:
            raise serializers.ValidationError({"file": "A MyAnimeList XML export file is required."})
        return attrs


class GoodreadsShelvesSerializer(serializers.Serializer):
    """Validate a Goodreads export sent to have its shelves read."""

    file = serializers.FileField()


class ImportResolveSerializer(serializers.Serializer):
    """Validate the title chosen for one an import couldn't find: a search row's ids."""

    media_type = serializers.CharField(max_length=20)
    source = serializers.ChoiceField(choices=Sources.values)
    media_id = serializers.CharField(max_length=36)


class LiveActivitySerializer(serializers.Serializer):
    """Validate the app's Live Activity push token for an import."""

    token = serializers.RegexField(r"^[0-9A-Fa-f]+$", max_length=200)
    environment = serializers.ChoiceField(choices=["production", "sandbox"])
    bundle_id = serializers.RegexField(r"^[A-Za-z0-9.-]+$", max_length=150)
