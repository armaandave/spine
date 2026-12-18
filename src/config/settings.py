"""Django settings for Yamtrack project."""

import json
import sys
import warnings
import zoneinfo
from datetime import timedelta
from pathlib import Path
from urllib.parse import urljoin, urlparse

from celery.schedules import crontab
from decouple import (
    Config,
    Csv,
    RepositorySecret,
    Undefined,
    UndefinedValueError,
    config,
    undefined,
)
from django.core.cache import CacheKeyWarning
from django.core.exceptions import ImproperlyConfigured

from config.cache_settings import cache_settings
from config.database_settings import sqlite_database

BASE_URL = config("BASE_URL", default=None)
if BASE_URL:
    FORCE_SCRIPT_NAME = BASE_URL

REDIS_PREFIX = config("REDIS_PREFIX", default=None)

# Build paths inside the project like this: BASE_DIR / 'subdir'.
BASE_DIR = Path(__file__).resolve().parent.parent


def secret(key, default=undefined, **kwargs):
    """Try to read a config value from a secret file.

    If only the filename is given, try to read from /run/secrets/<key>.
    If an absolute path is specified, try to read from this path.
    """
    if isinstance(default, Undefined):
        default = None

    file = config(key, default, **kwargs)

    if file is None:
        return undefined
    if file == default:
        return default

    path = Path(file)
    try:
        if path.is_absolute():
            secret_value = Config(RepositorySecret(path.parent))(
                path.stem,
                default,
                **kwargs,
            )
        else:
            secret_value = Config(RepositorySecret())(file, default, **kwargs)
    except (
        FileNotFoundError,
        IsADirectoryError,
        UndefinedValueError,
    ) as err:
        msg = f"File from {key} not found. Please check the path and filename."
        raise UndefinedValueError(msg) from err
    else:
        if isinstance(secret_value, str):
            return secret_value.strip()
        return secret_value


# Quick-start development settings - unsuitable for production
# See https://docs.djangoproject.com/en/stable/howto/deployment/checklist/

# SECURITY WARNING: keep the secret key used in production secret!
SECRET_KEY = config(
    "SECRET",
    default=secret("SECRET_FILE", default="ifx7bdUWo5EwC2NQNihjRjOrW00Cdv5Y"),
)


# SECURITY WARNING: don't run with debug turned on in production!
DEBUG = config("DEBUG", default=False, cast=bool)

INTERNAL_IPS = ["127.0.0.1"]

# Per-request timing breakdown (Server-Timing header + log line); see app/request_timing.py
SERVER_TIMING = config("SERVER_TIMING", default=DEBUG, cast=bool)

ALLOWED_HOSTS = config("ALLOWED_HOSTS", default="*", cast=Csv())

if ALLOWED_HOSTS != ["*"]:
    if "localhost" not in ALLOWED_HOSTS:
        ALLOWED_HOSTS.append("localhost")
    if "127.0.0.1" not in ALLOWED_HOSTS:
        ALLOWED_HOSTS.append("127.0.0.1")


CSRF_TRUSTED_ORIGINS = config("CSRF", default="", cast=Csv())

URLS = config("URLS", default="", cast=Csv())

for url in URLS:
    CSRF_TRUSTED_ORIGINS.append(url)
    ALLOWED_HOSTS.append(urlparse(url).hostname)

if BASE_URL:
    CSRF_COOKIE_PATH = BASE_URL + "/"

SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")

# Application definition

INSTALLED_APPS = [
    "corsheaders",
    "django.contrib.auth",
    "django.contrib.admin",
    "django.contrib.contenttypes",
    "django.contrib.sessions",
    "django.contrib.messages",
    "django.contrib.staticfiles",
    "app",
    "ai",
    "api",
    "events",
    "integrations",
    "lists",
    "social",
    "streaming",
    "users",
    "debug_toolbar",
    "django_celery_beat",
    "django_celery_results",
    "django_select2",
    "drf_spectacular",
    "rest_framework",
    "rest_framework_simplejwt.token_blacklist",
    "simple_history",
    "widget_tweaks",
    "health_check",
    "allauth",
    "allauth.account",
    "allauth.socialaccount",
    "django.contrib.humanize",
]

MIDDLEWARE = [
    "app.middleware.ServerTimingMiddleware",
    "debug_toolbar.middleware.DebugToolbarMiddleware",
    "django.middleware.security.SecurityMiddleware",
    "corsheaders.middleware.CorsMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
    "django.contrib.auth.middleware.LoginRequiredMiddleware",
    "simple_history.middleware.HistoryRequestMiddleware",
    "allauth.account.middleware.AccountMiddleware",
    "app.middleware.ProviderAPIErrorMiddleware",
    "app.middleware.APICalendarTimezoneMiddleware",
    "app.middleware.APIRatingScaleMiddleware",
]

YAMTRACK_AUTO_LOGIN_USERNAME = config("YAMTRACK_AUTO_LOGIN_USERNAME", default=None)
if YAMTRACK_AUTO_LOGIN_USERNAME:
    _index = MIDDLEWARE.index("django.contrib.auth.middleware.AuthenticationMiddleware")
    # This allows auto-login if the user is not already authenticated.
    MIDDLEWARE.insert(_index + 1, "app.middleware.AutoLoginMiddleware")

ROOT_URLCONF = "config.urls"

TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": [BASE_DIR / "templates"],
        "APP_DIRS": DEBUG,  # Only use APP_DIRS when DEBUG=True (no custom loaders)
        "OPTIONS": {
            "context_processors": [
                "django.template.context_processors.debug",
                "django.template.context_processors.request",
                "django.contrib.auth.context_processors.auth",
                "django.contrib.messages.context_processors.messages",
                "django.template.context_processors.media",
                "app.context_processors.export_vars",
                "app.context_processors.media_enums",
                "app.context_processors.persistent_messages",
                "django.template.context_processors.request",
            ],
        },
    },
]

# Disable template caching in production only
if not DEBUG:
    TEMPLATES[0]["APP_DIRS"] = False
    TEMPLATES[0]["OPTIONS"]["loaders"] = [
        ("django.template.loaders.cached.Loader", [
            "django.template.loaders.filesystem.Loader",
            "django.template.loaders.app_directories.Loader",
        ]),
    ]

AUTHENTICATION_BACKENDS = [
    "django.contrib.auth.backends.ModelBackend",
    "allauth.account.auth_backends.AuthenticationBackend",
]

WSGI_APPLICATION = "config.wsgi.application"

# Database
# https://docs.djangoproject.com/en/stable/ref/settings/#databases

# create db folder if it doesn't exist
Path(BASE_DIR / "db").mkdir(parents=True, exist_ok=True)

if config("DB_HOST", default=None):
    DATABASES = {
        "default": {
            "ENGINE": "django.db.backends.postgresql",
            "HOST": config("DB_HOST"),
            "NAME": config("DB_NAME", default=secret("DB_NAME_FILE")),
            "USER": config("DB_USER", default=secret("DB_USER_FILE")),
            "PASSWORD": config("DB_PASSWORD", default=secret("DB_PASSWORD_FILE")),
            "PORT": config("DB_PORT"),
            "OPTIONS": {
                # Per process. psycopg's default keeps 4 open in every process (each
                # gunicorn worker, Celery child and beat) even when idle; the most stays
                # 4, one per gunicorn thread, and idle processes keep 1.
                "pool": {
                    "min_size": config("DB_POOL_MIN_SIZE", default=1, cast=int),
                    "max_size": config("DB_POOL_MAX_SIZE", default=4, cast=int),
                },
            },
        },
    }

    sslmode = config("DB_SSL_MODE", default=None)
    if sslmode:
        DATABASES["default"]["OPTIONS"]["sslmode"] = sslmode

    sslcertmode = config("DB_SSL_CERT_MODE", default=None)
    if sslcertmode:
        DATABASES["default"]["OPTIONS"]["sslcertmode"] = sslcertmode

else:
    DATABASES = {
        "default": sqlite_database(BASE_DIR / "db" / "db.sqlite3"),
    }

# Cache
# https://docs.djangoproject.com/en/stable/topics/cache/
CACHE_TIMEOUT = 86400  # 24 hours
REDIS_URL = config("REDIS_URL", default="redis://localhost:6379")
KEY_PREFIX = f"{REDIS_PREFIX}" if REDIS_PREFIX else ""
CACHES = cache_settings(
    debug=DEBUG,
    dev_cache=config("DEV_CACHE", default=""),
    redis_url=REDIS_URL,
    key_prefix=KEY_PREFIX,
    timeout=CACHE_TIMEOUT,
)

# not using Memcached, ignore CacheKeyWarning
# https://docs.djangoproject.com/en/stable/topics/cache/#cache-key-warnings
warnings.simplefilter("ignore", CacheKeyWarning)


# Password validation
# https://docs.djangoproject.com/en/stable/ref/settings/#auth-password-validators

AUTH_PASSWORD_VALIDATORS = [
    {
        "NAME": "django.contrib.auth.password_validation.MinimumLengthValidator",
    },
]

# Logging
# https://docs.djangoproject.com/en/stable/topics/logging/
LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "loggers": {
        "requests_ratelimiter.requests_ratelimiter": {
            "level": "WARNING",
        },
        "psycopg": {
            "level": "DEBUG" if DEBUG else "WARNING",
        },
        "urllib3": {
            "level": "WARNING",
        },
        "celery.utils.functional": {
            "level": "WARNING",
        },
        "fakeredis": {
            "level": "WARNING",
        },
    },
    "formatters": {
        "verbose": {
            # format consistent with gunicorn's
            "format": "[{asctime}] [{process}] [{levelname}] {message}",
            "datefmt": "%Y-%m-%d %H:%M:%S %z",
            "style": "{",
        },
    },
    "handlers": {
        "console": {
            "class": "logging.StreamHandler",
            "formatter": "verbose",
            "level": "DEBUG" if DEBUG else "INFO",
        },
    },
    "root": {"handlers": ["console"], "level": "DEBUG" if DEBUG else "INFO"},
}

# Internationalization
# https://docs.djangoproject.com/en/stable/topics/i18n/

LANGUAGE_CODE = "en-us"

TIME_ZONE = config("TZ", default="UTC")

USE_I18N = True

USE_TZ = True

# Static files (CSS, JavaScript, Images)
# https://docs.djangoproject.com/en/stable/howto/static-files/

STATIC_URL = "static/"
STATIC_ROOT = BASE_DIR / "staticfiles"

STATICFILES_DIRS = [BASE_DIR / "static"]

if BASE_URL:
    STATIC_URL = f"{BASE_URL}/static/"

# Share links (api.services.sharing). Empty SHARE_BASE_URL: links use the address the app
# called, api.spine-api.com in production; set it once Spine has its own domain.
SHARE_BASE_URL = config("SHARE_BASE_URL", default="")
# The apps an iPhone opens share links in (apple-app-site-association): Team ID + bundle ID.
SHARE_APP_IDS = config("SHARE_APP_IDS", default="9996G8V95S.com.armaan.Spine", cast=Csv())
# Where a share page's "Get Spine" goes: the TestFlight "Friends" link until Spine is on the App Store.
SPINE_GET_APP_URL = config("SPINE_GET_APP_URL", default="https://testflight.apple.com/join/uJBJNpqh")

# Media files (User uploads)
MEDIA_URL = "media/"
MEDIA_ROOT = BASE_DIR / "media"

if BASE_URL:
    MEDIA_URL = f"{BASE_URL}/media/"

# Default primary key field type
# https://docs.djangoproject.com/en/stable/ref/settings/#default-auto-field

DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

# Auth settings

LOGIN_URL = "account_login"

LOGIN_REDIRECT_URL = "home"

AUTH_USER_MODEL = "users.User"

# Yamtrack settings

# For CSV imports
FILE_UPLOAD_MAX_MEMORY_SIZE = 10 * 1024 * 1024  # 10 MB

VERSION = config("VERSION", default="dev")

MUSICBRAINZ_CONTACT = config(
    "MUSICBRAINZ_CONTACT",
    default="github@fuzzygrim.com",
)
MUSIC_DEFAULT_MARKET = config("MUSIC_DEFAULT_MARKET", default="US")
# Where-to-watch region for users who have not picked one.
STREAMING_DEFAULT_REGION = config("STREAMING_DEFAULT_REGION", default="US")
LISTENBRAINZ_TOKEN = config(
    "LISTENBRAINZ_TOKEN",
    default=secret("LISTENBRAINZ_TOKEN_FILE", ""),
)
# Apple Music API key, used to sign the server's developer tokens.
APPLE_MUSIC_TEAM_ID = config("APPLE_MUSIC_TEAM_ID", default="")
APPLE_MUSIC_KEY_ID = config("APPLE_MUSIC_KEY_ID", default="")
APPLE_MUSIC_PRIVATE_KEY = config("APPLE_MUSIC_PRIVATE_KEY", default="")  # base64 of the .p8, one line
# Apple push key, used to send follow notifications. Unset, nothing is sent.
APNS_TEAM_ID = config("APNS_TEAM_ID", default="")
APNS_KEY_ID = config("APNS_KEY_ID", default="")
APNS_PRIVATE_KEY = config("APNS_PRIVATE_KEY", default="")  # base64 of the .p8, one line
# Where new music albums come from: "apple_music", or anything else for MusicBrainz.
MUSIC_CATALOG_DEFAULT = "apple_music"
MUSIC_CATALOG_SOURCE = config("MUSIC_CATALOG_SOURCE", default=MUSIC_CATALOG_DEFAULT)

ADMIN_ENABLED = config("ADMIN_ENABLED", default=False, cast=bool)

TRACK_TIME = config("TRACK_TIME", default=True, cast=bool)

MUSIC_ENABLED = config("MUSIC_ENABLED", default=DEBUG, cast=bool)
# Media pages count a poster's colors in the background the first time it's shown. Off in tests, which never download.
POSTER_PALETTE_COUNTING = True
EXTERNAL_RATING_PERSON_PREPARATION_ENABLED = config(
    "EXTERNAL_RATING_PERSON_PREPARATION_ENABLED",
    default=False,
    cast=bool,
)
MUSICBRAINZ_EXTERNAL_RATINGS_ENABLED = config(
    "MUSICBRAINZ_EXTERNAL_RATINGS_ENABLED",
    default=False,
    cast=bool,
)

TZ = zoneinfo.ZoneInfo(TIME_ZONE)

IMG_NONE = "https://www.themoviedb.org/assets/2/v4/glyphicons/basic/glyphicons-basic-38-picture-grey-c2ebdbb057f2a7614185931650f8cee23fa137b93812ccb132b9df511df1cfac.svg"

REQUEST_TIMEOUT = 120  # seconds
PER_PAGE = 24

# Every AI model is asked through Spine's own Cloudflare AI Gateway, so its spend is on one
# bill: https://gateway.ai.cloudflare.com/v1/<account id>/spine, and a token that can only
# run AI through it.
AI_GATEWAY_URL = config("AI_GATEWAY_URL", default="")
AI_GATEWAY_TOKEN = config("AI_GATEWAY_TOKEN", default="")
# The AI chat's model. "anthropic/<model>" is Claude through Anthropic's own API; any other
# id goes through the gateway's OpenAI-style API ("groq/...", "workers-ai/@cf/...").
AI_MODEL = config("AI_MODEL", default="anthropic/claude-haiku-5-5")
# The guide's words are written by this model; AI_MODEL does its tool work.
AI_VOICE_MODEL = config("AI_VOICE_MODEL", default="anthropic/claude-sonnet-5-5")
# A small fast model that writes the replies that steer a suggestion while he thinks;
# empty means preset replies only. Groq answers in time: Workers AI's copy takes 1.5 s.
AI_FAST_MODEL = config("AI_FAST_MODEL", default="groq/openai/gpt-oss-120b")
# Keep how each turn of the guide went (what his line was told, timings, costs) for its
# evals. Never in production: it quotes people's diaries.
AI_GUIDE_TRACE = DEBUG

TMDB_API = config(
    "TMDB_API",
    default=secret(
        "TMDB_API_FILE",
        "61572be02f0a068658828f6396aacf60",
    ),
)
TMDB_NSFW = config("TMDB_NSFW", default=False, cast=bool)
TMDB_LANG = config("TMDB_LANG", default="en")

TVDB_API = config(
    "TVDB_API",
    default=secret(
        "TVDB_API_FILE",
        "91b5c503-23f1-4181-be23-64ad8b8e8bc1",
    ),
)

MAL_API = config(
    "MAL_API",
    default=secret(
        "MAL_API_FILE",
        "25b5581dafd15b3e7d583bb79e9a1691",
    ),
)
MAL_NSFW = config("MAL_NSFW", default=False, cast=bool)

MU_NSFW = config("MU_NSFW", default=False, cast=bool)

IGDB_ID = config(
    "IGDB_ID",
    default=secret(
        "IGDB_ID_FILE",
        "8wqmm7x1n2xxtnz94lb8mthadhtgrt",
    ),
)
IGDB_SECRET = config(
    "IGDB_SECRET",
    default=secret(
        "IGDB_SECRET_FILE",
        "ovbq0hwscv58hu46yxn50hovt4j8kj",
    ),
)
IGDB_NSFW = config("IGDB_NSFW", default=False, cast=bool)

STEAM_API_KEY = config(
    "STEAM_API_KEY",
    default=secret(
        "STEAM_API_KEY_FILE",
        "",
    ),  # Generate default key https://steamcommunity.com/dev/apikey
)

STEAMGRIDDB_API_KEY = config(
    "STEAMGRIDDB_API_KEY",
    default=secret(
        "STEAMGRIDDB_API_KEY_FILE",
        "",
    ),
)

HARDCOVER_API = config(
    "HARDCOVER_API",
    default=secret(
        "HARDCOVER_API_FILE",
        "Bearer "
        "eyJhbGciOiJIUzI1NiJ9."
        "eyJpc3MiOiJIYXJkY292ZXIiLCJ2ZXJzaW9uIjoiOCIsImp0aSI6IjMzNDhiNGE1"
        "LWIzYTUtNDAxMy1hODU3LWQ4NGI1OTdmYmI3ZCIsImFwcGxpY2F0aW9uSWQi"
        "OjIsInN1YiI6IjM0OTUxIiwiYXVkIjoiMSIsImlkIjoiMzQ5NTEiLCJsb2dnZWRJ"
        "biI6dHJ1ZSwiaWF0IjoxNzc4ODQzMTE1LCJleHAiOjE4MTAzNzkxMTUsImh0dHBz"
        "Oi8vaGFzdXJhLmlvL2p3dC9jbGFpbXMiOnsieC1oYXN1cmEtYWxsb3dlZC1yb2xl"
        "cyI6WyJ1c2VyIl0sIngtaGFzdXJhLWRlZmF1bHQtcm9sZSI6InVzZXIiLCJ4"
        "LWhhc3VyYS1yb2xlIjoidXNlciIsIlgtaGFzdXJhLXVzZXItaWQiOiIzNDk1MSJ9"
        "LCJ1c2VyIjp7ImlkIjozNDk1MX19."
        "j4MVAEi_-w2N7DuiMgAxkfVc6RuKd88AHrOyzF5xLyU",
    ),
)
HARDCOVER_API = HARDCOVER_API.strip()
if not HARDCOVER_API.startswith("Bearer "):
    msg = "HARDCOVER_API must start with 'Bearer '."
    raise ImproperlyConfigured(msg)

NYT_BOOKS_API_KEY = config(
    "NYT_BOOKS_API_KEY",
    default=secret("NYT_BOOKS_API_KEY_FILE", ""),
).strip()

COMICVINE_API = config(
    "COMICVINE_API",
    default=secret(
        "COMICVINE_API_FILE",
        "cdab0706269e4bca03a096fbc39920dadf7e4992",
    ),
)

TRAKT_API = config(
    "TRAKT_API",
    default=secret(
        "TRAKT_API_FILE",
        "b4d9702b11cfaddf5e863001f68ce9d4394b678926e8a3f64d47bf69a55dd0fe",
    ),
)

TRAKT_API_SECRET = config(
    "TRAKT_API_SECRET",
    default=secret(
        "TRAKT_API_SECRET_FILE",
        "",
    ),
)

ANILIST_ID = config(
    "ANILIST_ID",
    default=secret(
        "ANILIST_ID_FILE",
        "",
    ),
)

ANILIST_SECRET = config(
    "ANILIST_SECRET",
    default=secret(
        "ANILIST_SECRET_FILE",
        "",
    ),
)

SIMKL_ID = config(
    "SIMKL_ID",
    default=secret(
        "SIMKL_ID_FILE",
        "a973e57e85d94068315d5ac29669d85da8abc0fb7aff1d22e00e04bdf1882578",
    ),
)
SIMKL_SECRET = config(
    "SIMKL_SECRET",
    default=secret(
        "SIMKL_SECRET_FILE",
        "1b548a88ac7884a757cc58a552842913a9337f3cab3a4905836c6dc305dda316",
    ),
)

MDBLIST_API = config(
    "MDBLIST_API",
    default=secret(
        "MDBLIST_API_FILE",
        "amflpjg68ju7wcqf5n2ugd315",
    ),
)

# Optional licensed IMDb API integration through AWS Data Exchange. Boto3 uses
# the standard AWS credential chain (for example, an instance role or
# AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY environment variables).
IMDB_API_KEY = config(
    "IMDB_API_KEY",
    default=secret("IMDB_API_KEY_FILE", ""),
)
IMDB_DATA_SET_ID = config("IMDB_DATA_SET_ID", default="")
IMDB_REVISION_ID = config("IMDB_REVISION_ID", default="")
IMDB_ASSET_ID = config("IMDB_ASSET_ID", default="")
IMDB_AWS_REGION = config("IMDB_AWS_REGION", default="us-east-1")

TESTING = False

HEALTHCHECK_CELERY_PING_TIMEOUT = config(
    "HEALTHCHECK_CELERY_PING_TIMEOUT",
    default=1,
    cast=int,
)

# Third party settings

DEBUG_TOOLBAR_CONFIG = {
    "SKIP_TEMPLATE_PREFIXES": (
        "django/forms/widgets/",
        "admin/widgets/",
    ),
    "ROOT_TAG_EXTRA_ATTRS": "hx-preserve",
}

SELECT2_CACHE_BACKEND = "default"
SELECT2_JS = [
    "js/libraries/jquery-3.7.1.min.js",
    "js/libraries/select2-4.1.0.min.js",
]
SELECT2_I18N_PATH = "js/i18n"
SELECT2_CSS = [
    "css/libraries/select2-4.1.0.min.css",
]
SELECT2_THEME = "tailwindcss-4"

# REST API settings

REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": [
        "rest_framework_simplejwt.authentication.JWTAuthentication",
        "rest_framework.authentication.SessionAuthentication",
    ],
    "DEFAULT_PERMISSION_CLASSES": [
        "rest_framework.permissions.IsAuthenticated",
    ],
    "DEFAULT_PAGINATION_CLASS": "api.pagination.StandardResultsSetPagination",
    "PAGE_SIZE": 25,
    "DEFAULT_SCHEMA_CLASS": "drf_spectacular.openapi.AutoSchema",
    "EXCEPTION_HANDLER": "api.exceptions.api_exception_handler",
    "DEFAULT_THROTTLE_CLASSES": [
        "rest_framework.throttling.AnonRateThrottle",
    ],
    "DEFAULT_THROTTLE_RATES": {
        "anon": "120/hour",
        "auth": "20/minute",
        "search": "60/minute",
    },
}

SIMPLE_JWT = {
    "ACCESS_TOKEN_LIFETIME": timedelta(minutes=15),
    "REFRESH_TOKEN_LIFETIME": timedelta(days=30),
    "ROTATE_REFRESH_TOKENS": True,
    "BLACKLIST_AFTER_ROTATION": True,
    "UPDATE_LAST_LOGIN": True,
    "AUTH_HEADER_TYPES": ("Bearer",),
}

SPECTACULAR_SETTINGS = {
    "TITLE": "Spine API",
    "DESCRIPTION": "REST API for Spine native clients.",
    "VERSION": "1.0.0",
    "SERVE_INCLUDE_SCHEMA": False,
}

CORS_ALLOWED_ORIGINS = config("CORS_ALLOWED_ORIGINS", default="", cast=Csv())
CORS_ALLOW_CREDENTIALS = True

# Celery settings

CELERY_BROKER_URL = config("CELERY_REDIS_URL", default=REDIS_URL)
CELERY_TIMEZONE = TIME_ZONE

if REDIS_PREFIX:
    CELERY_BROKER_TRANSPORT_OPTIONS = {
        "global_keyprefix": f"{REDIS_PREFIX}",
        "queue_prefix": f"{REDIS_PREFIX}",
    }

CELERY_WORKER_HIJACK_ROOT_LOGGER = False
CELERY_WORKER_CONCURRENCY = 1
CELERY_WORKER_MAX_TASKS_PER_CHILD = 1
CELERY_BEAT_SYNC_EVERY = 1

CELERY_TASK_TRACK_STARTED = True
CELERY_TASK_TIME_LIMIT = 60 * 60 * 6  # 6 hours

CELERY_RESULT_EXTENDED = True
CELERY_RESULT_BACKEND = "django-db"
CELERY_CACHE_BACKEND = "default"
CELERY_RESULT_EXPIRES = 60 * 60 * 24 * 7  # 7 days
CELERY_BEAT_SCHEDULER = "django_celery_beat.schedulers:DatabaseScheduler"

# https://docs.celeryq.dev/en/stable/userguide/configuration.html#task-serializer
CELERY_TASK_SERIALIZER = "pickle"
# https://docs.celeryq.dev/en/stable/userguide/configuration.html#std-setting-accept_content
CELERY_ACCEPT_CONTENT = ["application/json", "application/x-python-serialize"]


DAILY_DIGEST_HOUR = config(
    "DAILY_DIGEST_HOUR",
    default=8,
    cast=int,
)
USER_MESSAGE_RETENTION_DAYS = config(
    "USER_MESSAGE_RETENTION_DAYS",
    default=30,
    cast=int,
)
CELERY_BEAT_SCHEDULE = {
    "reload_calendar": {
        "task": "Reload calendar",
        "schedule": 60 * 60 * 24,  # every 24 hours
    },
    "send_release_notifications": {
        "task": "Send release notifications",
        "schedule": 60 * 10,  # every 10 minutes
    },
    "refresh_aired_tv": {
        "task": "Refresh aired TV",
        "schedule": 60 * 60,  # every hour; reopens shows whose next episode aired
    },
    "refresh_aired_anime": {
        "task": "Refresh aired anime",
        "schedule": 60 * 60,  # every hour; reopens anime whose next episode aired
    },
    "fill_anime_titles": {
        "task": "Fill anime titles",
        "schedule": 60 * 60,  # every hour; fills English titles Spine hasn't read yet
    },
    "send_daily_digest": {
        "task": "Send daily digest",
        "schedule": crontab(hour=DAILY_DIGEST_HOUR, minute=0),
    },
    "cleanup_user_messages": {
        "task": "Cleanup user messages",
        "schedule": 60 * 60 * 24,  # every 24 hours
    },
    "queue_stale_external_ratings": {
        "task": "Queue stale external ratings",
        "schedule": 60 * 60 * 24,  # every 24 hours
    },
    "queue_stale_streaming_availability": {
        "task": "Queue stale streaming availability",
        "schedule": 60 * 60 * 6,  # every 6 hours
    },
    "sync_nyt_featured_lists": {
        "task": "Sync NYT featured lists",
        "schedule": 60 * 60 * 24,  # every 24 hours
    },
    "dispatch_featured_lists": {
        "task": "Dispatch featured lists",
        "schedule": 60,  # every minute; queues only the lists that are due
        # django_celery_beat's DatabaseScheduler reads "expire_seconds" and drops "expires".
        "options": {"queue": "featured", "expire_seconds": 55},
    },
    "refresh_music_genre_albums": {
        "task": "Refresh music genre albums",
        "schedule": crontab(hour=4, minute=30, day_of_week="mon"),  # weekly
    },
    "fill_apple_album_bridges": {
        "task": "Fill Apple album bridges",
        "schedule": 60 * 5,  # every 5 minutes; a run works at most a minute
        "options": {"expire_seconds": 60 * 4},
    },
    "link_genre_albums_to_apple": {
        "task": "Link genre albums to Apple",
        "schedule": 60 * 60,  # hourly; a run works at most 10 minutes
        "options": {"expire_seconds": 60 * 50},
    },
    "sweep_item_metadata": {
        "task": "Sweep item metadata",
        # every hour; fills what was tracked or logged lately, resumes the metadata fill
        "schedule": 60 * 60,
    },
}

# Featured lists run on their own worker ([program:celery-featured]), so long imports
# on the default queue never delay an award night. The music genre refresh (about
# an hour of ListenBrainz and Wikipedia requests), the hourly linking of genre albums to
# Apple Music and the metadata fill (hours of ~30 s chunks and the hourly sweep) run
# there too, off the default queue.
CELERY_TASK_ROUTES = {
    "Dispatch featured lists": {"queue": "featured"},
    "Sync featured list": {"queue": "featured"},
    "Refresh music genre albums": {"queue": "featured"},
    "Link genre albums to Apple": {"queue": "featured"},
    "Fill item metadata": {"queue": "featured"},
    "Sweep item metadata": {"queue": "featured"},
}

# Lets the weekly review agent read /api/v1/lists/featured/health/ with the
# X-Spine-Report-Token header. Empty disables the token path (staff only).
FEATURED_REPORT_TOKEN = config(
    "FEATURED_REPORT_TOKEN",
    default=secret("FEATURED_REPORT_TOKEN_FILE", ""),
)

# Requests featured-list syncs may make per UTC day (app/providers/quota.py). They
# share the app's Hardcover key, which has a daily quota on top of ~60 a minute, and
# Open Library's 20 a minute. Once a budget is spent, entries that need the provider
# wait for the next day; the app's own search and pages are never limited by this.
FEATURED_HARDCOVER_DAILY_BUDGET = config(
    "FEATURED_HARDCOVER_DAILY_BUDGET", default=1000, cast=int
)
FEATURED_OPENLIBRARY_DAILY_BUDGET = config(
    "FEATURED_OPENLIBRARY_DAILY_BUDGET", default=2000, cast=int
)

IS_PROD = not any(cmd in sys.argv for cmd in ("runserver", "test"))
if IS_PROD:
    ALLAUTH_TRUSTED_CLIENT_IP_HEADER = "X-Real-IP"
if CSRF_TRUSTED_ORIGINS:
    # Check if all origins start with http:// or https://
    all_http = all(
        origin.startswith("http://") for origin in CSRF_TRUSTED_ORIGINS if origin
    )
    all_https = all(
        origin.startswith("https://") for origin in CSRF_TRUSTED_ORIGINS if origin
    )

    if all_http:
        ACCOUNT_DEFAULT_HTTP_PROTOCOL = "http"
    elif all_https:
        ACCOUNT_DEFAULT_HTTP_PROTOCOL = "https"
    else:
        # Mixed protocols or invalid formats, use config value
        ACCOUNT_DEFAULT_HTTP_PROTOCOL = config(
            "ACCOUNT_DEFAULT_HTTP_PROTOCOL",
            default="https",
        )
else:
    # Empty CSRF_TRUSTED_ORIGINS, default to http
    ACCOUNT_DEFAULT_HTTP_PROTOCOL = "http"

ACCOUNT_LOGOUT_REDIRECT_URL = config(
    "ACCOUNT_LOGOUT_REDIRECT_URL",
    default="/accounts/login/?loggedout=1",
)
ACCOUNT_SESSION_REMEMBER = True
ACCOUNT_USER_MODEL_EMAIL_FIELD = None
ACCOUNT_FORMS = {
    "login": "users.forms.CustomLoginForm",
    "signup": "users.forms.CustomSignupForm",
}

if BASE_URL:
    # Join base only if relative URL
    if not urlparse(ACCOUNT_LOGOUT_REDIRECT_URL).netloc:
        ACCOUNT_LOGOUT_REDIRECT_URL = urljoin(BASE_URL, ACCOUNT_LOGOUT_REDIRECT_URL)
    SESSION_COOKIE_PATH = BASE_URL + "/"

SOCIALACCOUNT_LOGIN_ON_GET = True

SOCIAL_PROVIDERS = config("SOCIAL_PROVIDERS", default="", cast=Csv())
INSTALLED_APPS += SOCIAL_PROVIDERS

SOCIALACCOUNT_PROVIDERS = config(
    "SOCIALACCOUNT_PROVIDERS",
    default=secret(
        "SOCIALACCOUNT_PROVIDERS_FILE",
        default="{}",
    ),
    cast=json.loads,
)

SOCIALACCOUNT_ONLY = config("SOCIALACCOUNT_ONLY", default=False, cast=bool)
if SOCIALACCOUNT_ONLY:
    ACCOUNT_EMAIL_VERIFICATION = "none"

REGISTRATION = config("REGISTRATION", default=True, cast=bool)
if not REGISTRATION:
    ACCOUNT_ADAPTER = "users.account_adapter.NoNewUsersAccountAdapter"

REDIRECT_LOGIN_TO_SSO = config("REDIRECT_LOGIN_TO_SSO", default=False, cast=bool)

SESSION_COOKIE_AGE = config("SESSION_COOKIE_AGE", default=60 * 60 * 24 * 14, cast=int)
