from rest_framework import serializers

from app.models import Status


class ImportSerializer(serializers.Serializer):
    """Validate mobile import requests."""

    mode = serializers.ChoiceField(choices=["new", "overwrite"])
    username = serializers.CharField(required=False, allow_blank=True)
    file = serializers.FileField(required=False)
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
