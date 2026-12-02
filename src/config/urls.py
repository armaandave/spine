"""Yamtrack base URL Configuration.

The `urlpatterns` list routes URLs to views. For more information please see:
    https://docs.djangoproject.com/en/stable/topics/http/urls/

"""

from allauth.account import views as allauth_account_views
from allauth.socialaccount import views as allauth_social_account_views
from allauth.urls import build_provider_urlpatterns
from django.conf import settings
from django.conf.urls.static import static
from django.contrib import admin
from django.contrib.auth.decorators import login_not_required
from django.urls import include, path, re_path, register_converter
from django.views.static import serve
from drf_spectacular.views import SpectacularAPIView, SpectacularSwaggerView
from redis.asyncio import Redis as RedisClient

from app.converters import MediaTypeChecker, SourceChecker
from api.services.sharing import TITLE_KINDS as _KINDS
from social import share_pages

try:
    from health_check.views import HealthCheckView
    SUPPORTS_CONFIGURED_HEALTH_CHECKS = True
except ImportError:
    from health_check.views import MainView as HealthCheckView
    SUPPORTS_CONFIGURED_HEALTH_CHECKS = False

# Register custom URL path converters used across included apps
TITLE_KINDS = "|".join(_KINDS)
register_converter(SourceChecker, "source")
register_converter(MediaTypeChecker, "media_type")

urlpatterns = [
    # Share links (api.services.sharing): the page a link opens, its card, and the file that lets
    # iPhones open them in Spine. Before the app's routes, which never start with "@".
    path(".well-known/apple-app-site-association", share_pages.apple_app_site_association),
    path("@<str:username>", share_pages.profile_page, name="share-profile"),
    path("@<str:username>/", share_pages.profile_page),
    path("@<str:username>/card.jpg", share_pages.profile_card, name="share-profile-card"),
    path("@<str:username>/<slug:kind>/<slug:slug>", share_pages.share_page, name="share-page"),
    path("@<str:username>/<slug:kind>/<slug:slug>/", share_pages.share_page),
    path("@<str:username>/<slug:kind>/<slug:slug>/card.jpg", share_pages.share_card, name="share-card"),
    re_path(rf"^(?P<kind>{TITLE_KINDS})/(?P<slug>[-\w]+)/?$", share_pages.title_page, name="share-title"),
    re_path(
        rf"^(?P<kind>{TITLE_KINDS})/(?P<slug>[-\w]+)/card\.jpg$",
        share_pages.title_card,
        name="share-title-card",
    ),
    path("api/v1/", include("api.urls")),
    path("api/schema/", SpectacularAPIView.as_view(), name="api-schema"),
    path(
        "api/docs/",
        SpectacularSwaggerView.as_view(url_name="api-schema"),
        name="api-docs",
    ),
    path("", include("app.urls")),
    path("", include("integrations.urls")),
    path("", include("users.urls")),
    path("", include("lists.urls")),
    path("", include("events.urls")),
    path("select2/", include("django_select2.urls")),
]

if SUPPORTS_CONFIGURED_HEALTH_CHECKS:
    health_check_view = HealthCheckView.as_view(
        checks=[
            "health_check.Cache",
            "health_check.Database",
            "health_check.contrib.celery.Ping",
            (
                "health_check.contrib.redis.Redis",
                {
                    "client_factory": lambda: RedisClient.from_url(
                        settings.REDIS_URL,
                    ),
                },
            ),
        ],
    )
else:
    health_check_view = HealthCheckView.as_view()

urlpatterns.append(path("health/", login_not_required(health_check_view)))

# Build the accounts URLs
account_patterns = [
    # see allauth/account/urls.py
    # login, logout, signup, account_inactive
    path("login/", allauth_account_views.login, name="account_login"),
    path("logout/", allauth_account_views.logout, name="account_logout"),
    path("signup/", allauth_account_views.signup, name="account_signup"),
    path(
        "account_inactive/",
        allauth_account_views.account_inactive,
        name="account_inactive",
    ),
    # social account base urls, see allauth/socialaccount/urls.py
    path(
        "3rdparty/",
        include(
            [
                path(
                    "login/cancelled/",
                    allauth_social_account_views.login_cancelled,
                    name="socialaccount_login_cancelled",
                ),
                path(
                    "login/error/",
                    allauth_social_account_views.login_error,
                    name="socialaccount_login_error",
                ),
                path(
                    "signup/",
                    allauth_social_account_views.signup,
                    name="socialaccount_signup",
                ),
                path(
                    "",
                    allauth_social_account_views.connections,
                    name="socialaccount_connections",
                ),
            ],
        ),
    ),
    *build_provider_urlpatterns(),
]

# Add the accounts URLs to the main urlpatterns
urlpatterns.append(path("accounts/", include(account_patterns)))

if settings.ADMIN_ENABLED:
    urlpatterns.append(path("admin/", admin.site.urls))

# Add debug toolbar if in DEBUG mode
if settings.DEBUG:
    urlpatterns.append(path("__debug__/", include("debug_toolbar.urls")))

# Serve media and static files in development
if settings.DEBUG:
    # The app loads images with a token, not a site login (nginx serves them in production).
    urlpatterns += static(
        settings.MEDIA_URL,
        view=login_not_required(serve),
        document_root=settings.MEDIA_ROOT,
    )
    urlpatterns += static(settings.STATIC_URL, document_root=settings.STATICFILES_DIRS[0] if settings.STATICFILES_DIRS else None)
