from django.db.models.signals import pre_delete
from django.dispatch import receiver

from social.models import ShareLink


@receiver(pre_delete, sender="app.DiaryEntry")
def forget_share_card(sender, instance, **kwargs):  # noqa: ARG001
    """Drop a deleted log's card; its link stays to say the log is gone."""
    link = ShareLink.objects.filter(entry=instance).first()
    if link is not None and link.picture:
        link.picture.delete(save=False)
        link.picture = ""
        link.picture_drawn_for = None
        link.save(update_fields=["picture", "picture_drawn_for"])
