"""Call Spine's own API inside the server, as one person, the way the app does.

Every tool goes through the same endpoints as the app, so the app's rules (logs,
Activity, notifications, ratings) apply to the agent too, and nothing is duplicated.
"""

import json
from urllib.parse import urlencode

from django.urls import resolve
from rest_framework.test import APIRequestFactory, force_authenticate

API_ROOT = "/api/v1/"
# Copied from the agent's own request, so links and host checks see the real server.
FORWARDED_META = (
    "HTTP_HOST",
    "SERVER_NAME",
    "SERVER_PORT",
    "wsgi.url_scheme",
    "HTTP_X_FORWARDED_PROTO",
    "HTTP_X_FORWARDED_HOST",
    "REMOTE_ADDR",
)


class ApiError(Exception):
    """The API answered with an error; ``message`` says why in plain words."""

    def __init__(self, status_code, data):
        """Keep the status and body the API answered with."""
        self.status_code = status_code
        self.data = data
        super().__init__(f"{status_code}: {describe(data)}")

    @property
    def message(self):
        if self.status_code == 404:
            return describe(self.data) or "Not found."
        if self.status_code == 403:
            return describe(self.data) or "You can't change that."
        return describe(self.data) or f"The request failed ({self.status_code})."

    @property
    def may_pass(self):
        """Whether a provider couldn't be reached: the same request may work soon."""
        return self.status_code == 503


def describe(data):
    """Turn an API error body into one line."""
    # TV and anime errors: {"error": {"code", "message", "fields", "request_id"}}.
    while isinstance(data, dict) and isinstance(data.get("error"), dict):
        data = data["error"]
    if isinstance(data, dict) and data.get("message"):
        return f"{describe(data['message'])} {describe(data.get('fields'))}".strip()
    if isinstance(data, dict) and list(data) == ["detail"]:
        data = data["detail"]
    if data is None:
        return ""
    if isinstance(data, str):
        return data
    if isinstance(data, list):
        return " ".join(describe(value) for value in data)
    if isinstance(data, dict):
        return " ".join(
            f"{key}: {describe(value)}" if key not in {"detail", "non_field_errors"} else describe(value)
            for key, value in data.items()
        )
    return str(data)


def call(outer_request, user, method, path, *, params=None, data=None):
    """Run one API request as ``user`` and return its data; ApiError on 4xx and 5xx."""
    url = API_ROOT + path.lstrip("/")
    query = urlencode({key: value for key, value in (params or {}).items() if value is not None}, doseq=True)
    extra = {key: outer_request.META[key] for key in FORWARDED_META if key in outer_request.META}
    request = APIRequestFactory().generic(
        method,
        f"{url}?{query}" if query else url,
        json.dumps(data, default=str) if data is not None else "",
        content_type="application/json",
        **extra,
    )
    force_authenticate(request, user=user)
    match = resolve(url)
    response = match.func(request, *match.args, **match.kwargs)
    body = getattr(response, "data", None)
    if response.status_code >= 400:
        raise ApiError(response.status_code, body)
    return body
