from celery import shared_task

from social import push


@shared_task(name="Send push notification")
def send_push(user_id, body, route):
    """Send a push to each of a user's phones."""
    return push.send(user_id, body, route)


@shared_task(name="Send like push")
def send_like_push(line_id, like_id):
    """Push a post's new likes, a minute after the like that scheduled it."""
    # Imported here: the notifications service imports this module.
    from api.services import notifications  # noqa: PLC0415

    return notifications.send_like_push(line_id, like_id)
