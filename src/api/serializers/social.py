from django.contrib.auth import get_user_model
from rest_framework import serializers

from social.models import ProgressChange, PushDevice


class LikeSerializer(serializers.Serializer):
    """Validate generic like target payloads."""

    target_type = serializers.ChoiceField(choices=["diary", "list"])
    target_id = serializers.IntegerField(min_value=1)


class ProgressFixSerializer(serializers.Serializer):
    """Validate what a progress row is fixed to: its number, its note, or both."""

    # Kept as sent: the row's unit decides whole numbers and decimals.
    value = serializers.DecimalField(max_digits=8, decimal_places=2, min_value=0, required=False)
    # Which number a game's day edits, when it saved both: its `edit.unit`.
    unit = serializers.CharField(required=False, allow_null=True)
    # Empty takes the note away and keeps the save (AC-11).
    note = serializers.CharField(required=False, allow_blank=True, max_length=ProgressChange.NOTE_LENGTH)
    contains_spoilers = serializers.BooleanField(required=False)

    def validate(self, attrs):
        """Refuse a fix that changes nothing."""
        if not attrs.keys() & {"value", "note", "contains_spoilers"}:
            raise serializers.ValidationError({"value": "This field is required."})
        return attrs


class CommentWriteSerializer(serializers.Serializer):
    """Validate a new comment: trimmed, and not empty."""

    body = serializers.CharField(max_length=2000)
    parent_id = serializers.IntegerField(min_value=1, required=False)
    # The same for every retry of one send; installed builds from before it send none.
    mutation_id = serializers.UUIDField(required=False)


class NotificationSettingsSerializer(serializers.ModelSerializer):
    """The three push switches: follows, comments and likes."""

    follows = serializers.BooleanField(source="push_follows", required=False)
    comments = serializers.BooleanField(source="push_comments", required=False)
    likes = serializers.BooleanField(source="push_likes", required=False)

    class Meta:
        """Read and write the user's push fields."""

        model = get_user_model()
        fields = ["follows", "comments", "likes"]


class PushDeviceSerializer(serializers.Serializer):
    """Validate a phone's Apple push token registration."""

    token = serializers.RegexField(r"^[0-9a-fA-F]{32,200}$")
    bundle_id = serializers.CharField(max_length=200)
    environment = serializers.ChoiceField(choices=PushDevice.Environment.choices)
