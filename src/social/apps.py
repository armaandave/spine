from django.apps import AppConfig


class SocialConfig(AppConfig):
    """Social graph and feed domain."""

    default_auto_field = "django.db.models.BigAutoField"
    name = "social"

    def ready(self):
        """Connect the social signals."""
        from social import signals  # noqa: F401, PLC0415
