from django.db.models.signals import post_delete, pre_delete
from django.dispatch import receiver

from social.models import ProfileShare, ShareLink, TitleShare


@receiver(pre_delete, sender="lists.CustomList")
def forget_list_share_card(sender, instance, **kwargs):  # noqa: ARG001
    """Drop a deleted list's card; its link stays to say the list is gone."""
    link = ShareLink.objects.filter(custom_list=instance).first()
    if link is not None and link.picture:
        link.picture.delete(save=False)
        link.picture = ""
        link.picture_drawn_for = None
        link.save(update_fields=["picture", "picture_drawn_for"])


@receiver(post_delete, sender=TitleShare)
@receiver(post_delete, sender=ProfileShare)
def delete_title_card_file(sender, instance, **kwargs):  # noqa: ARG001
    """Remove a title's or profile's card file with its link."""
    if instance.picture:
        instance.picture.storage.delete(instance.picture.name)


@receiver(pre_delete, sender="app.DiaryEntry")
def forget_share_card(sender, instance, **kwargs):  # noqa: ARG001
    """Drop a deleted log's card; its link stays to say the log is gone."""
    link = ShareLink.objects.filter(entry=instance).first()
    if link is not None and link.picture:
        link.picture.delete(save=False)
        link.picture = ""
        link.picture_drawn_for = None
        link.save(update_fields=["picture", "picture_drawn_for"])


@receiver(post_delete, sender=ShareLink)
def delete_share_card_file(sender, instance, **kwargs):  # noqa: ARG001
    """Remove a link's card file with the link (an account's links go with it)."""
    if instance.picture:
        instance.picture.storage.delete(instance.picture.name)
