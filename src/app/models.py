import logging
import uuid
from types import SimpleNamespace

from django.apps import apps
from django.conf import settings
from django.core.validators import (
    DecimalValidator,
    MaxValueValidator,
    MinValueValidator,
)
from django.db import models, transaction
from django.db.models import (
    CheckConstraint,
    Count,
    F,
    Max,
    Prefetch,
    Q,
    UniqueConstraint,
    Window,
)
from django.db.models.functions import RowNumber
from django.utils import timezone
from model_utils import FieldTracker
from model_utils.fields import MonitorField
from simple_history.models import HistoricalRecords
from simple_history.utils import bulk_create_with_history, bulk_update_with_history

import app
import events
import users
from app import providers
from app.mixins import CalendarTriggerMixin, in_dry_run
from django.core.exceptions import ValidationError

logger = logging.getLogger(__name__)


class Sources(models.TextChoices):
    """Choices for the source of the item."""

    TMDB = "tmdb", "The Movie Database"
    MAL = "mal", "MyAnimeList"
    MANGAUPDATES = "mangaupdates", "MangaUpdates"
    IGDB = "igdb", "Internet Game Database"
    OPENLIBRARY = "openlibrary", "Open Library"
    HARDCOVER = "hardcover", "Hardcover"
    COMICVINE = "comicvine", "Comic Vine"
    MUSICBRAINZ = "musicbrainz", "MusicBrainz"
    APPLE_MUSIC = "apple_music", "Apple Music"
    MANUAL = "manual", "Manual"


class MediaTypes(models.TextChoices):
    """Choices for the media type of the item."""

    TV = "tv", "TV Show"
    SEASON = "season", "TV Season"
    EPISODE = "episode", "Episode"
    MOVIE = "movie", "Movie"
    ANIME = "anime", "Anime"
    MANGA = "manga", "Manga"
    GAME = "game", "Game"
    BOOK = "book", "Book"
    COMIC = "comic", "Comic"
    MUSIC = "music", "Music"


PRIMARY_MEDIA_TYPES = (
    MediaTypes.MOVIE.value,
    MediaTypes.TV.value,
    MediaTypes.ANIME.value,
    MediaTypes.MANGA.value,
    MediaTypes.GAME.value,
    MediaTypes.BOOK.value,
    MediaTypes.COMIC.value,
    MediaTypes.MUSIC.value,
)

USER_OWNED_MEDIA_TYPES = (
    MediaTypes.TV.value,
    MediaTypes.SEASON.value,
    MediaTypes.MOVIE.value,
    MediaTypes.ANIME.value,
    MediaTypes.MANGA.value,
    MediaTypes.GAME.value,
    MediaTypes.BOOK.value,
    MediaTypes.COMIC.value,
    MediaTypes.MUSIC.value,
)


class Item(CalendarTriggerMixin, models.Model):
    """Model to store basic information about media items."""

    # limited by uuid for manual entries
    media_id = models.CharField(max_length=36)
    source = models.CharField(
        max_length=20,
        choices=Sources,
    )
    media_type = models.CharField(
        max_length=10,
        choices=MediaTypes,
        default=MediaTypes.MOVIE.value,
    )
    title = models.TextField()
    image = models.URLField()  # if add default, custom media entry will show the value
    season_number = models.PositiveIntegerField(null=True, blank=True)
    episode_number = models.PositiveIntegerField(null=True, blank=True)
    poster_accent_color = models.CharField(max_length=8, blank=True, default="")
    total_pages = models.PositiveIntegerField(null=True, blank=True)  # For books
    # A manga's chapters or a comic's issues so far, from the provider; null when it
    # lists none (docs/manga-comics-tracking-contract.md, MC-002, MC-003).
    series_total = models.PositiveIntegerField(null=True, blank=True)
    release_date = models.DateField(null=True, blank=True)
    release_year = models.PositiveIntegerField(null=True, blank=True)
    runtime_minutes = models.PositiveIntegerField(null=True, blank=True)
    # Deprecated compatibility columns; ExternalRating owns durable provider state.
    letterboxd_rating = models.DecimalField(
        null=True,
        blank=True,
        max_digits=4,
        decimal_places=2,
    )
    imdb_rating = models.DecimalField(
        null=True,
        blank=True,
        max_digits=4,
        decimal_places=2,
    )
    rotten_tomatoes_rating = models.DecimalField(
        null=True,
        blank=True,
        max_digits=5,
        decimal_places=2,
    )
    filter_metadata_updated_at = models.DateTimeField(null=True, blank=True)
    # The metadata rules (api.services.item_metadata.CURRENT_METADATA_VERSION) this
    # Item was last filled under; 0 means never filled completely. The database default
    # keeps code from before 0088 (a rollback) inserting Items.
    metadata_version = models.PositiveSmallIntegerField(default=0, db_default=0)
    # The last fill attempt that failed for a temporary reason; null when none did.
    metadata_attempted_at = models.DateTimeField(null=True, blank=True)
    # An anime's shown title (AN-705): its English title, or the original when it has none.
    # Empty until Spine has read one. Other media types never set it.
    display_title = models.TextField(blank=True, default="", db_default="")

    class Meta:
        """Meta options for the model."""

        constraints = [
            # Ensures items without season/episode numbers are unique
            UniqueConstraint(
                fields=["media_id", "source", "media_type"],
                condition=Q(season_number__isnull=True, episode_number__isnull=True),
                name="unique_item_without_season_episode",
            ),
            # Ensures seasons are unique within a show
            UniqueConstraint(
                fields=["media_id", "source", "media_type", "season_number"],
                condition=Q(season_number__isnull=False, episode_number__isnull=True),
                name="unique_item_with_season",
            ),
            # Ensures episodes are unique within a season
            UniqueConstraint(
                fields=[
                    "media_id",
                    "source",
                    "media_type",
                    "season_number",
                    "episode_number",
                ],
                condition=Q(season_number__isnull=False, episode_number__isnull=False),
                name="unique_item_with_season_episode",
            ),
            # Enforces that season items must have a season number but no episode number
            CheckConstraint(
                condition=Q(
                    media_type=MediaTypes.SEASON.value,
                    season_number__isnull=False,
                    episode_number__isnull=True,
                )
                | ~Q(media_type=MediaTypes.SEASON.value),
                name="season_number_required_for_season",
            ),
            # Enforces that episode items must have both season and episode numbers
            CheckConstraint(
                condition=Q(
                    media_type=MediaTypes.EPISODE.value,
                    season_number__isnull=False,
                    episode_number__isnull=False,
                )
                | ~Q(media_type=MediaTypes.EPISODE.value),
                name="season_and_episode_required_for_episode",
            ),
            # Prevents season/episode numbers from being set on non-TV media types
            CheckConstraint(
                condition=Q(
                    ~Q(
                        media_type__in=[
                            MediaTypes.SEASON.value,
                            MediaTypes.EPISODE.value,
                        ],
                    ),
                    season_number__isnull=True,
                    episode_number__isnull=True,
                )
                | Q(media_type__in=[MediaTypes.SEASON.value, MediaTypes.EPISODE.value]),
                name="no_season_episode_for_other_types",
            ),
            # Validate source choices
            CheckConstraint(
                condition=Q(source__in=Sources.values),
                name="%(app_label)s_%(class)s_source_valid",
            ),
            # Validate media_type choices
            CheckConstraint(
                condition=Q(media_type__in=MediaTypes.values),
                name="%(app_label)s_%(class)s_media_type_valid",
            ),
        ]
        ordering = ["media_id"]
        indexes = [
            models.Index(fields=["media_type", "release_year"]),
            models.Index(fields=["media_type", "release_date"]),
            models.Index(fields=["media_type", "runtime_minutes"]),
            models.Index(fields=["media_type", "letterboxd_rating"]),
            models.Index(fields=["media_type", "imdb_rating"]),
            models.Index(fields=["media_type", "rotten_tomatoes_rating"]),
        ]

    @property
    def shown_title(self):
        """Return the title Spine shows: an anime's English one once it has it (AN-705)."""
        if self.media_type == MediaTypes.ANIME.value and self.display_title:
            return self.display_title
        return self.title

    def __str__(self):
        """Return the name of the item."""
        name = self.shown_title
        if self.season_number is not None:
            name += f" S{self.season_number}"
            if self.episode_number is not None:
                name += f"E{self.episode_number}"
        return name

    @classmethod
    def generate_manual_id(cls):
        """Generate a new ID for manual items.

        Uses a UUID to ensure uniqueness.
        """
        return str(uuid.uuid4())

    def fetch_releases(self, delay):
        """Fetch releases for the item."""
        # A dry run's status change is rolled back: it mustn't queue a calendar reload.
        if self._disable_calendar_triggers or in_dry_run():
            return

        if self.media_type == MediaTypes.SEASON.value:
            # Get or create the TV item for this season
            try:
                tv_item = Item.objects.get(
                    media_id=self.media_id,
                    source=self.source,
                    media_type=MediaTypes.TV.value,
                )
            except Item.DoesNotExist:
                # Get metadata for the TV show
                tv_metadata = providers.services.get_media_metadata(
                    MediaTypes.TV.value,
                    self.media_id,
                    self.source,
                )
                tv_item = Item.objects.create(
                    media_id=self.media_id,
                    source=self.source,
                    media_type=MediaTypes.TV.value,
                    title=tv_metadata["title"],
                    image=tv_metadata["image"],
                )
                from api.services.item_metadata import store_item_metadata  # noqa: PLC0415

                store_item_metadata(tv_item, tv_metadata)
                logger.info("Created TV item %s for season %s", tv_item, self)

            # Process the TV item instead of the season
            items_to_process = [tv_item]
        else:
            items_to_process = [self]

        if delay:
            events.tasks.reload_calendar.delay(items_to_process=items_to_process)
        else:
            events.tasks.reload_calendar(items_to_process=items_to_process)


class HomePicture(models.Model):
    """The one site-wide picture on every user's Home, chosen by an admin (single row, pk=1)."""

    item = models.ForeignKey(Item, on_delete=models.CASCADE, related_name="+")
    backdrop_url = models.URLField(max_length=1000)
    set_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            CheckConstraint(
                condition=Q(pk=1),
                name="home_picture_single_row",
            ),
        ]


class ExternalRating(models.Model):
    """Cached external rating outcome for an exact item identity."""

    class Status(models.TextChoices):
        AVAILABLE = "available", "Available"
        UNAVAILABLE = "unavailable", "Unavailable"
        FAILED = "failed", "Failed"

    item = models.ForeignKey(
        Item,
        on_delete=models.CASCADE,
        related_name="external_ratings",
        db_index=False,
    )
    rating_source = models.CharField(max_length=50)
    value = models.DecimalField(
        max_digits=12,
        decimal_places=4,
        null=True,
        blank=True,
    )
    max_value = models.DecimalField(
        max_digits=12,
        decimal_places=4,
        null=True,
        blank=True,
    )
    vote_count = models.PositiveBigIntegerField(null=True, blank=True)
    canonical_url = models.URLField(max_length=2048, null=True, blank=True)
    status = models.CharField(max_length=20, choices=Status)
    last_attempted_at = models.DateTimeField()
    last_success_at = models.DateTimeField(null=True, blank=True)
    last_error = models.CharField(max_length=1000, blank=True, default="")

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=["item", "rating_source"],
                name="app_extrating_item_source_uniq",
            ),
            CheckConstraint(
                condition=Q(status__in=["available", "unavailable", "failed"]),
                name="app_extrating_status_valid",
            ),
            CheckConstraint(
                condition=Q(value__isnull=True) | Q(value__gte=0),
                name="app_extrating_value_nonnegative",
            ),
            CheckConstraint(
                condition=Q(max_value__isnull=True) | Q(max_value__gt=0),
                name="app_extrating_max_positive",
            ),
            CheckConstraint(
                condition=Q(value__isnull=True)
                | (
                    Q(max_value__isnull=False)
                    & Q(value__lte=F("max_value"))
                    & Q(last_success_at__isnull=False)
                ),
                name="app_extrating_stored_value_valid",
            ),
            CheckConstraint(
                condition=~Q(status="available") | Q(value__isnull=False),
                name="app_extrating_available_valid",
            ),
        ]
        indexes = [
            models.Index(
                fields=["rating_source", "value"],
                name="app_extrating_source_value_idx",
            ),
            models.Index(
                fields=["rating_source", "status", "last_attempted_at"],
                name="app_extrating_scan_idx",
            ),
        ]


class MediaSeries(models.Model):
    """A complete provider-backed series or collection."""

    source = models.CharField(max_length=20, choices=Sources)
    series_id = models.CharField(max_length=255)
    media_type = models.CharField(max_length=10, choices=MediaTypes)
    name = models.TextField()
    item_count = models.PositiveIntegerField(default=0)
    items = models.ManyToManyField(
        Item,
        through="MediaSeriesItem",
        related_name="media_series",
    )
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=["source", "media_type", "series_id"],
                name="app_mediaseries_identity_uniq",
            ),
        ]
        ordering = ["name", "id"]


class MediaSeriesItem(models.Model):
    """One ordered member of a complete provider-backed series."""

    series = models.ForeignKey(
        MediaSeries,
        on_delete=models.CASCADE,
        related_name="memberships",
    )
    item = models.ForeignKey(
        Item,
        on_delete=models.CASCADE,
        related_name="series_memberships",
    )
    position = models.PositiveIntegerField(null=True, blank=True)

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=["series", "item"],
                name="app_mediaseriesitem_member_uniq",
            ),
        ]
        ordering = ["position", "id"]


class ItemFilterFacet(models.Model):
    """Indexed multi-value filter facets for stored media items."""

    class FacetType(models.TextChoices):
        GENRE = "genre", "Genre"
        LANGUAGE = "language", "Language"
        THEME = "theme", "Theme"
        # The title's original language as an English name, once per title.
        ORIGINAL_LANGUAGE = "original_language", "Original language"

    item = models.ForeignKey(
        Item,
        on_delete=models.CASCADE,
        related_name="filter_facets",
    )
    facet_type = models.CharField(max_length=20, choices=FacetType.choices)
    value = models.CharField(max_length=100)

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=["item", "facet_type", "value"],
                name="app_itemfilterfacet_unique_item_type_value",
            ),
        ]
        indexes = [
            models.Index(fields=["facet_type", "value"]),
            models.Index(fields=["item", "facet_type"]),
        ]
        ordering = ["facet_type", "value"]

    def __str__(self):
        """Return a readable facet label."""
        return f"{self.facet_type}: {self.value}"


class ItemCredit(models.Model):
    """A person credited on a title, stored from its provider metadata (STAT-219).

    Movies keep their directors and top 15 billed cast, TV shows their creators and
    top 15 cast (show level), albums their artists and books their authors.
    store_item_metadata (api.services.item_metadata) replaces an Item's credits
    whenever the metadata carries them; nothing else writes them.
    """

    class Role(models.TextChoices):
        DIRECTOR = "director", "Director"
        CAST = "cast", "Cast"
        CREATOR = "creator", "Creator"
        ARTIST = "artist", "Artist"
        AUTHOR = "author", "Author"

    item = models.ForeignKey(
        Item,
        on_delete=models.CASCADE,
        related_name="credits",
    )
    person_source = models.CharField(max_length=20, choices=Sources)
    person_id = models.CharField(max_length=64)
    name = models.CharField(max_length=255)
    role = models.CharField(max_length=10, choices=Role.choices)
    # The provider's order: billing for cast, listing order otherwise.
    order = models.PositiveSmallIntegerField(default=0)
    image_url = models.CharField(max_length=500, blank=True, default="")

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=["item", "person_source", "person_id", "role"],
                name="app_itemcredit_unique_item_person_role",
            ),
        ]
        indexes = [
            # Stats: one role's credits of a set of titles, grouped by person.
            models.Index(fields=["role", "item"], name="app_itemcredit_role_item_idx"),
            # The diary drill-down: one person's titles.
            models.Index(fields=["person_source", "person_id"], name="app_itemcredit_person_idx"),
        ]
        ordering = ["item", "role", "order", "id"]

    def __str__(self):
        """Return a readable credit."""
        return f"{self.name} ({self.role})"


class MusicGenreAlbum(models.Model):
    """A popular album filed under one MusicBrainz genre, for genre pages.

    Rebuilt weekly from ListenBrainz and Wikipedia by
    ``musicbrainz.refresh_genre_albums``.
    """

    genre = models.CharField(max_length=255)
    release_group_mbid = models.CharField(max_length=36)
    title = models.TextField()
    artist = models.TextField(blank=True, default="")
    release_date = models.CharField(max_length=10, blank=True, default="")
    # English Wikipedia reads of the album's article since mid-2015.
    page_views = models.PositiveBigIntegerField(default=0)
    listeners = models.PositiveIntegerField()
    listens = models.PositiveBigIntegerField()
    # Title and artist without case or accents, padded with spaces so music
    # search can match whole words (" beyonce ").
    search_text = models.TextField(blank=True, default="")

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=["genre", "release_group_mbid"],
                name="app_musicgenrealbum_genre_album_uniq",
            ),
        ]
        indexes = [
            models.Index(
                fields=["genre", "-page_views", "-listeners"],
                name="app_musicgenrealbum_rank_idx",
            ),
        ]
        ordering = ["-page_views", "-listeners", "-listens", "id"]

    def __str__(self):
        """Return a readable genre entry."""
        return f"{self.genre}: {self.title}"


class MusicAlbumLink(models.Model):
    """One MusicBrainz release group Spine has matched, or tried to match, to Apple Music.

    See docs/music/apple-music-catalog.md.
    """

    class Status(models.TextChoices):
        MATCHED = "matched", "Matched"
        REVIEW = "review", "Needs review"
        UNMATCHED = "unmatched", "Unmatched"
        APPLIED = "applied", "Applied"
        REVERTED = "reverted", "Reverted"

    class Method(models.TextChoices):
        UPC_EXACT = "upc_exact", "Exact barcode"
        UPC_FAMILY = "upc_family", "Barcode family"
        ISRC = "isrc", "Shared songs"
        SEARCH = "search", "Search"
        WIKIDATA = "wikidata", "Wikidata"
        BRIDGE = "bridge", "Bridge"
        MANUAL = "manual", "Manual pick"

    release_group_mbid = models.CharField(max_length=36, unique=True)
    apple_album_id = models.CharField(max_length=36, blank=True, default="", db_index=True)
    # Set once the row is applied: the Item that now holds the album's data.
    item = models.ForeignKey(
        Item,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="music_album_links",
    )
    status = models.CharField(max_length=20, choices=Status)
    method = models.CharField(max_length=20, choices=Method, blank=True, default="")
    # 1, 2 or 3; empty for manual and bridge rows.
    tier = models.PositiveSmallIntegerField(null=True, blank=True)
    # MusicBrainz genre names.
    genres = models.JSONField(default=list, blank=True)
    # The exact Spotify album link, when MusicBrainz has one.
    spotify_url = models.URLField(max_length=2048, blank=True, default="")
    apple_title = models.TextField(blank=True, default="")
    apple_image = models.URLField(max_length=2048, blank=True, default="")
    # The Item's fields before the move, so it can be undone.
    previous = models.JSONField(default=dict, blank=True)
    # Rows moved between Items (model, pk, from item, to item), so it can be undone.
    moved_rows = models.JSONField(default=list, blank=True)
    checked_at = models.DateTimeField(null=True, blank=True)
    applied_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        """Return a readable link."""
        return f"{self.release_group_mbid} -> {self.apple_album_id or '-'} ({self.status})"


class AppleAlbum(models.Model):
    """One Apple Music album ID Spine has seen: its listing identity and MusicBrainz bridge."""

    apple_album_id = models.CharField(max_length=36, unique=True)
    # The listing identity this ID belongs to; equal to apple_album_id for identities.
    canonical_id = models.CharField(max_length=36, db_index=True)
    upc = models.CharField(max_length=14, blank=True, default="")
    release_group_mbid = models.CharField(max_length=36, blank=True, default="", db_index=True)
    # Apple's normalized title equals the release group's title.
    same_title = models.BooleanField(default=False)
    # MusicBrainz's first release date; text, because it can be partial ("1994-12").
    first_release_date = models.CharField(max_length=10, blank=True, default="")
    spotify_url = models.URLField(max_length=2048, blank=True, default="")
    spotify_exact = models.BooleanField(default=False)
    # MusicBrainz genre names.
    genres = models.JSONField(default=list, blank=True)
    bridge_checked_at = models.DateTimeField(null=True, blank=True)

    def __str__(self):
        """Return a readable album ID."""
        return f"{self.apple_album_id} -> {self.canonical_id}"


class BookCreditOverride(models.Model):
    """Curator decision for one provider book credit on an author page."""

    class Disposition(models.TextChoices):
        PRIMARY = "primary", "Primary work"
        ADDITIONAL = "additional", "Additional work"
        HIDDEN = "hidden", "Hidden"

    author_source = models.CharField(max_length=20, choices=Sources)
    author_id = models.CharField(max_length=36)
    book_source = models.CharField(max_length=20, choices=Sources)
    book_id = models.CharField(max_length=36)
    disposition = models.CharField(max_length=20, choices=Disposition)
    display_title = models.CharField(max_length=255, blank=True, default="")
    note = models.CharField(max_length=500, blank=True, default="")

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=[
                    "author_source",
                    "author_id",
                    "book_source",
                    "book_id",
                ],
                name="app_bookcreditoverride_unique_credit",
            ),
        ]
        indexes = [
            models.Index(
                fields=["author_source", "author_id"],
                name="app_bookcredit_author_idx",
            ),
        ]
        ordering = ["author_source", "author_id", "display_title", "book_id"]

    def __str__(self):
        """Return a readable curator decision."""
        title = self.display_title or self.book_id
        return f"{self.author_id}: {title} ({self.disposition})"


class MediaLike(models.Model):
    """Canonical user-level like for a media item."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    item = models.ForeignKey(Item, on_delete=models.CASCADE, related_name="media_likes")
    created_at = models.DateTimeField(default=timezone.now)

    class Meta:
        constraints = [
            UniqueConstraint(
                fields=["user", "item"],
                name="app_medialike_unique_user_item",
            ),
        ]
        indexes = [
            models.Index(fields=["user", "-created_at", "-id"]),
            models.Index(fields=["item", "-created_at"]),
        ]
        ordering = ["-created_at", "-id"]


class MediaManager(models.Manager):
    """Custom manager for media models."""

    def get_historical_models(self):
        """Return list of historical model names."""
        return [f"historical{media_type}" for media_type in MediaTypes.values]

    def get_media_list(self, user, media_type, status_filter, sort_filter, search=None):
        """Get media list based on filters, sorting and search."""
        model = apps.get_model(app_label="app", model_name=media_type)
        queryset = model.objects.filter(user=user.id)

        if status_filter != users.models.MediaStatusChoices.ALL:
            queryset = queryset.filter(status=status_filter)

        if search:
            queryset = queryset.filter(item__title__icontains=search)

        queryset = queryset.annotate(
            repeats=Window(
                expression=Count("id"),
                partition_by=[F("item")],
            ),
            row_number=Window(
                expression=RowNumber(),
                partition_by=[F("item")],
                order_by=F("created_at").desc(),
            ),
        ).filter(row_number=1)

        queryset = queryset.select_related("item")
        queryset = self._apply_prefetch_related(queryset, media_type)

        if sort_filter:
            return self._sort_media_list(queryset, sort_filter, media_type)
        return queryset

    def _apply_prefetch_related(self, queryset, media_type):
        """Apply appropriate prefetch_related based on media type."""
        # Apply media-specific prefetches
        if media_type == MediaTypes.TV.value:
            return queryset.prefetch_related(
                Prefetch(
                    "seasons",
                    queryset=Season.objects.select_related("item"),
                ),
                Prefetch(
                    "seasons__episodes",
                    queryset=Episode.objects.select_related("item"),
                ),
            )

        base_queryset = queryset.prefetch_related(
            Prefetch(
                "item__event_set",
                queryset=events.models.Event.objects.all(),
                to_attr="prefetched_events",
            ),
        )

        if media_type == MediaTypes.SEASON.value:
            return base_queryset.prefetch_related(
                Prefetch(
                    "episodes",
                    queryset=Episode.objects.select_related("item"),
                ),
            )

        if media_type in (MediaTypes.MANGA.value, MediaTypes.COMIC.value):
            # Each row's `series` state reads its attempts.
            return base_queryset.prefetch_related("attempts")

        return base_queryset

    def _sort_media_list(self, queryset, sort_filter, media_type=None):
        """Sort media list using SQL sorting with annotations for calculated fields."""
        if media_type == MediaTypes.TV.value:
            return self._sort_tv_media_list(queryset, sort_filter)
        if media_type == MediaTypes.SEASON.value:
            return self._sort_season_media_list(queryset, sort_filter)

        return self._sort_generic_media_list(queryset, sort_filter)

    def _sort_tv_media_list(self, queryset, sort_filter):
        """Sort TV media list based on the sort criteria."""
        if sort_filter == "start_date":
            # Annotate with the minimum start_date from related seasons/episodes
            queryset = queryset.annotate(
                calculated_start_date=models.Min(
                    "seasons__episodes__end_date",
                    filter=models.Q(seasons__item__season_number__gt=0),
                ),
            )
            return queryset.order_by(
                models.F("calculated_start_date").asc(nulls_last=True),
                models.functions.Lower("item__title"),
            )

        if sort_filter == "end_date":
            # Annotate with the maximum end_date from related seasons/episodes
            queryset = queryset.annotate(
                calculated_end_date=models.Max(
                    "seasons__episodes__end_date",
                    filter=models.Q(seasons__item__season_number__gt=0),
                ),
            )
            return queryset.order_by(
                models.F("calculated_end_date").desc(nulls_last=True),
                models.functions.Lower("item__title"),
            )

        if sort_filter == "progress":
            # Annotate with the sum of episodes watched (excluding season 0)
            queryset = queryset.annotate(
                # Count episodes in regular seasons (season_number > 0)
                calculated_progress=models.Count(
                    "seasons__episodes",
                    filter=models.Q(seasons__item__season_number__gt=0),
                ),
            )
            return queryset.order_by(
                "-calculated_progress",
                models.functions.Lower("item__title"),
            )

        # Default to generic sorting
        return self._sort_generic_media_list(queryset, sort_filter)

    def _sort_season_media_list(self, queryset, sort_filter):
        """Sort Season media list based on the sort criteria."""
        if sort_filter == "start_date":
            # Annotate with the minimum end_date from related episodes
            queryset = queryset.annotate(
                calculated_start_date=models.Min("episodes__end_date"),
            )
            return queryset.order_by(
                models.F("calculated_start_date").asc(nulls_last=True),
                models.functions.Lower("item__title"),
            )

        if sort_filter == "end_date":
            # Annotate with the maximum end_date from related episodes
            queryset = queryset.annotate(
                calculated_end_date=models.Max("episodes__end_date"),
            )
            return queryset.order_by(
                models.F("calculated_end_date").desc(nulls_last=True),
                models.functions.Lower("item__title"),
            )

        if sort_filter == "progress":
            # Annotate with the maximum episode number
            queryset = queryset.annotate(
                calculated_progress=models.Max("episodes__item__episode_number"),
            )
            return queryset.order_by(
                "-calculated_progress",
                models.functions.Lower("item__title"),
            )

        # Default to generic sorting
        return self._sort_generic_media_list(queryset, sort_filter)

    def _sort_generic_media_list(self, queryset, sort_filter):
        """Apply generic sorting logic for all media types."""
        # Handle sorting by date fields with special null handling
        if sort_filter in ("start_date", "end_date"):
            # For start_date, sort ascending (earliest first)
            if sort_filter == "start_date":
                return queryset.order_by(
                    models.F(sort_filter).asc(nulls_last=True),
                    models.functions.Lower("item__title"),
                )
            # For other date fields, sort descending (latest first)
            return queryset.order_by(
                models.F(sort_filter).desc(nulls_last=True),
                models.functions.Lower("item__title"),
            )

        # Handle sorting by Item fields
        item_fields = [f.name for f in Item._meta.fields]
        if sort_filter in item_fields:
            if sort_filter == "title":
                from app.anime_titles import shown_title_order  # noqa: PLC0415

                # Case-insensitive, by the title shown: an anime's English one (AN-705).
                return queryset.order_by(shown_title_order())
            # Default sorting for other Item fields
            return queryset.order_by(
                f"-item__{sort_filter}",
                models.functions.Lower("item__title"),
            )

        # Default sorting by media field
        return queryset.order_by(
            models.F(sort_filter).desc(nulls_last=True),
            models.functions.Lower("item__title"),
        )

    def get_home_status(
        self,
        user,
        status,
        sort_by,
        items_limit,
        specific_media_type=None,
    ):
        """Get a home media list for a specific status grouped by media type."""
        list_by_type = {}
        media_types = self._get_media_types_to_process(user, specific_media_type)

        for media_type in media_types:
            # Get base media list for the requested status
            media_list = self.get_media_list(
                user=user,
                media_type=media_type,
                status_filter=status,
                sort_filter=None,
            )

            if not media_list:
                continue

            # Annotate with max_progress and next_event
            self.annotate_max_progress(media_list, media_type)
            self._annotate_next_event(media_list)

            # Sort the media list
            sorted_list = self._sort_home_media(media_list, sort_by)

            # Apply pagination
            total_count = len(sorted_list)
            if specific_media_type:
                paginated_list = sorted_list[items_limit:]
            else:
                paginated_list = sorted_list[:items_limit]

            list_by_type[media_type] = {
                "items": paginated_list,
                "total": total_count,
            }

        return list_by_type

    def _get_media_types_to_process(self, user, specific_media_type):
        """Determine which media types to process based on user settings."""
        if specific_media_type:
            return [specific_media_type]

        # Get active types excluding TV (TV shows are tracked at season level)
        return [
            media_type
            for media_type in user.get_enabled_media_types()
            if media_type != MediaTypes.TV.value
        ]

    def _annotate_next_event(self, media_list):
        """Annotate next_event for media items."""
        current_time = timezone.now()

        for media in media_list:
            # Get future events sorted by datetime
            future_events = sorted(
                [
                    event
                    for event in getattr(media.item, "prefetched_events", [])
                    if event.datetime > current_time
                ],
                key=lambda e: e.datetime,
            )

            media.next_event = future_events[0] if future_events else None

    def _sort_home_media(self, media_list, sort_by):
        """Sort home media based on the selected sort criteria."""
        # Define primary sort functions based on sort_by
        primary_sort_functions = {
            users.models.HomeSortChoices.UPCOMING: lambda x: (
                x.next_event is None,
                x.next_event.datetime if x.next_event else None,
            ),
            users.models.HomeSortChoices.RECENT: lambda x: (
                -timezone.datetime.timestamp(
                    x.progressed_at if x.progressed_at is not None else x.created_at,
                )
            ),
            users.models.HomeSortChoices.COMPLETION: lambda x: (
                x.max_progress is None,
                -(
                    x.progress / x.max_progress * 100
                    if x.max_progress and x.max_progress > 0
                    else 0
                ),
            ),
            users.models.HomeSortChoices.EPISODES_LEFT: lambda x: (
                x.max_progress is None,
                (x.max_progress - x.progress if x.max_progress else 0),
            ),
            users.models.HomeSortChoices.TITLE: lambda x: x.item.title.lower(),
        }

        primary_sort_function = primary_sort_functions[sort_by]

        return sorted(
            media_list,
            key=lambda x: (
                primary_sort_function(x),
                -timezone.datetime.timestamp(
                    x.progressed_at if x.progressed_at is not None else x.created_at,
                ),
                x.item.title.lower(),
            ),
        )

    def annotate_max_progress(self, media_list, media_type):
        """Annotate max_progress for all media items."""
        current_datetime = timezone.now()

        if media_type in [MediaTypes.MOVIE.value, MediaTypes.MUSIC.value]:
            for media in media_list:
                media.max_progress = 1
            return

        if media_type == MediaTypes.TV.value:
            self._annotate_tv_released_episodes(media_list, current_datetime)
            return

        if media_type == MediaTypes.BOOK.value:
            prime_edition_pages(media_list)
            for media in media_list:
                media.max_progress = media.total_pages
            return

        if media_type in (MediaTypes.MANGA.value, MediaTypes.COMIC.value):
            # The provider's total, never calendar events (MC-002, MC-003).
            for media in media_list:
                media.max_progress = media.item.series_total
            return

        # For other media types, calculate max_progress from events
        # Create a dictionary mapping item_id to max content_number
        max_progress_dict = {}

        item_ids = [media.item.id for media in media_list]

        # Fetch all relevant events in a single query
        events_data = events.models.Event.objects.filter(
            item_id__in=item_ids,
            datetime__lte=current_datetime,
        ).values("item_id", "content_number")

        # Process events to find max content number per item
        for event in events_data:
            item_id = event["item_id"]
            content_number = event["content_number"]
            if content_number is not None:
                current_max = max_progress_dict.get(item_id, 0)
                max_progress_dict[item_id] = max(current_max, content_number)

        for media in media_list:
            media.max_progress = max_progress_dict.get(media.item.id)

    def _annotate_tv_released_episodes(self, tv_list, current_datetime):
        """Annotate TV shows with the number of released episodes."""
        # Prefetch all relevant events in one query
        released_events = events.models.Event.objects.filter(
            item__media_id__in=[tv.item.media_id for tv in tv_list],
            item__source=tv_list[0].item.source if tv_list else None,
            item__media_type=MediaTypes.SEASON.value,
            item__season_number__gt=0,
            datetime__lte=current_datetime,
            content_number__isnull=False,
        ).select_related("item")

        # Create a dictionary to store max episode numbers per season per show
        released_episodes = {}

        for event in released_events:
            media_id = event.item.media_id
            season_number = event.item.season_number
            episode_number = event.content_number

            if media_id not in released_episodes:
                released_episodes[media_id] = {}

            if (
                season_number not in released_episodes[media_id]
                or episode_number > released_episodes[media_id][season_number]
            ):
                released_episodes[media_id][season_number] = episode_number

        # Calculate total released episodes per TV show
        for tv in tv_list:
            tv_episodes = released_episodes.get(tv.item.media_id, {})
            tv.max_progress = sum(tv_episodes.values()) if tv_episodes else 0

    def fetch_media_for_items(self, media_types, item_ids, user, status_filter=None):
        """Fetch media objects for given items, optionally filtering by status.

        Args:
            media_types: Iterable of media type strings to query
            item_ids: QuerySet or list of item IDs to fetch media for
            user: User to filter media by
            status_filter: Optional status value to filter by

        Returns:
            dict mapping item_id to media object
        """
        media_by_item_id = {}

        for media_type in media_types:
            model = apps.get_model("app", media_type)

            if media_type == MediaTypes.EPISODE.value:
                filter_kwargs = {
                    "item__in": item_ids,
                    "related_season__user": user,
                }
                if status_filter:
                    filter_kwargs["related_season__status"] = status_filter
            else:
                filter_kwargs = {
                    "item__in": item_ids,
                    "user": user,
                }
                if status_filter:
                    filter_kwargs["status"] = status_filter

            queryset = model.objects.filter(**filter_kwargs).select_related("item")
            queryset = self._apply_prefetch_related(queryset, media_type)
            self.annotate_max_progress(queryset, media_type)

            for entry in queryset:
                media_by_item_id.setdefault(entry.item_id, entry)

        return media_by_item_id

    def get_media(
        self,
        user,
        media_type,
        instance_id,
    ):
        """Get user media object given the media type and item."""
        model = apps.get_model(app_label="app", model_name=media_type)
        params = self._get_media_params(
            user,
            media_type,
            instance_id,
        )

        return model.objects.get(**params)

    def get_media_prefetch(
        self,
        user,
        media_type,
        instance_id,
    ):
        """Get user media object with prefetch_related applied."""
        model = apps.get_model(app_label="app", model_name=media_type)
        params = self._get_media_params(
            user,
            media_type,
            instance_id,
        )

        queryset = model.objects.filter(**params)

        queryset = self._apply_prefetch_related(queryset, media_type)
        self.annotate_max_progress(queryset, media_type)

        return queryset.get()

    def _get_media_params(
        self,
        user,
        media_type,
        instance_id,
    ):
        """Get the common filter parameters for media queries."""
        params = {"id": instance_id}

        if media_type == MediaTypes.EPISODE.value:
            params["related_season__user"] = user
        else:
            params["user"] = user

        return params

    def filter_media(
        self,
        user,
        media_id,
        media_type,
        source,
        season_number=None,
        episode_number=None,
    ):
        """Filter media objects based on parameters."""
        model = apps.get_model(app_label="app", model_name=media_type)
        params = self._filter_media_params(
            media_type,
            media_id,
            source,
            user,
            season_number,
            episode_number,
        )

        return model.objects.filter(**params)

    def filter_media_prefetch(
        self,
        user,
        media_id,
        media_type,
        source,
        season_number=None,
        episode_number=None,
    ):
        """Filter user media object with prefetch_related applied."""
        queryset = self.filter_media(
            user,
            media_id,
            media_type,
            source,
            season_number,
            episode_number,
        ).select_related("item")
        queryset = self._apply_prefetch_related(queryset, media_type)
        self.annotate_max_progress(queryset, media_type)

        return queryset

    def _filter_media_params(
        self,
        media_type,
        media_id,
        source,
        user,
        season_number=None,
        episode_number=None,
    ):
        """Get the common filter parameters for media queries."""
        params = {
            "item__media_type": media_type,
            "item__source": source,
            "item__media_id": media_id,
        }

        if media_type == MediaTypes.SEASON.value:
            params["item__season_number"] = season_number
            params["user"] = user
        elif media_type == MediaTypes.EPISODE.value:
            params["item__season_number"] = season_number
            params["item__episode_number"] = episode_number
            params["related_season__user"] = user
        else:
            params["user"] = user

        return params


class Status(models.TextChoices):
    """Choices for item status."""

    COMPLETED = "Completed", "Completed"
    IN_PROGRESS = "In progress", "In Progress"
    PLANNING = "Planning", "Planning"
    PAUSED = "Paused", "Paused"
    DROPPED = "Dropped", "Dropped"


class UserMessageLevel(models.TextChoices):
    """Choices for persistent user messages."""

    SUCCESS = "success", "Success"
    WARNING = "warning", "Warning"
    ERROR = "error", "Error"
    INFO = "info", "Info"


class UserMessage(models.Model):
    """Persistent user notification shown in the toast UI."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    level = models.CharField(
        max_length=20,
        choices=UserMessageLevel,
        default=UserMessageLevel.INFO,
    )
    message = models.TextField()
    created_at = models.DateTimeField(auto_now_add=True)
    shown_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        """Meta options for the model."""

        ordering = ["created_at"]
        indexes = [
            models.Index(
                fields=["user", "shown_at"],
                name="app_umsg_user_shown_idx",
            ),
        ]

    def __str__(self):
        """Return the message text."""
        return self.message

    @property
    def tags(self):
        """Return a Django-messages-compatible level tag."""
        return self.level


# Values app.tv_tracking works out for a show and its seasons from the stored facts
# (viewings, logs, marks, choices) and writes with QuerySet.update (TV-207). They are
# caches, so they keep no history.
TV_STATE_CACHE_FIELD_NAMES = (
    "reconciled_at",
    "state_version",
    "watched_count",
    "aired_count",
    "episode_count",
    "up_next_season",
    "up_next_episode",
    "up_next_air_date",
    "up_next_is_new",
    "next_air_season",
    "next_air_episode",
    "next_air_date",
    "finished",
    "caught_up",
    "last_watched_on",
    "last_activity_on",
    "last_activity_at",
    "is_started",
    "first_gap_episode",
    "finish_offers",
)


class Media(models.Model):
    """Abstract model for all media types."""

    history = HistoricalRecords(
        cascade_delete_history=True,
        inherit=True,
        excluded_fields=[
            "item",
            "progressed_at",
            "user",
            "related_tv",
            "created_at",
            # TV and Season values worked out from the facts (TV-207); they write no history.
            *TV_STATE_CACHE_FIELD_NAMES,
            # What an anime's stored total is; the total itself is one of those values.
            "total_is_written",
        ],
    )

    created_at = models.DateTimeField(auto_now_add=True)
    item = models.ForeignKey(Item, on_delete=models.CASCADE)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    score = models.DecimalField(
        null=True,
        blank=True,
        max_digits=3,
        decimal_places=1,
        validators=[
            DecimalValidator(3, 1),
            MinValueValidator(0),
            MaxValueValidator(10),
        ],
    )
    progress = models.PositiveIntegerField(default=0)
    progressed_at = MonitorField(monitor="progress")
    status = models.CharField(
        max_length=20,
        choices=Status,
        default=Status.COMPLETED.value,
    )
    start_date = models.DateTimeField(null=True, blank=True)
    end_date = models.DateTimeField(null=True, blank=True)
    notes = models.TextField(blank=True, default="")

    class Meta:
        """Meta options for the model."""

        abstract = True
        ordering = ["user", "item", "-created_at"]

    def __str__(self):
        """Return the title of the media."""
        return self.item.__str__()

    def save(self, *args, **kwargs):
        """Save the media instance."""
        if self.tracker.has_changed("progress"):
            self.process_progress()

        if self.tracker.has_changed("status"):
            self.process_status()

        super().save(*args, **kwargs)

    def create_user_message(self, message, level):
        """Create a persistent user notification."""
        message_context = str(self)
        if message_context and not message.startswith(message_context):
            message = f"{message_context} {message}"

        logger.info("Creating user message for %s: %s", self.user, message)

        UserMessage.objects.create(
            user=self.user,
            level=level,
            message=message,
        )

    def process_progress(self):
        """Update fields depending on the progress of the media."""
        if self.progress < 0:
            self.progress = 0
        elif self.status == Status.IN_PROGRESS.value:
            max_progress = providers.services.get_media_metadata(
                self.item.media_type,
                self.item.media_id,
                self.item.source,
            ).get("max_progress")

            if max_progress:
                self.progress = min(self.progress, max_progress)

                if self.progress == max_progress:
                    self.status = Status.COMPLETED.value

                    now = timezone.now().replace(second=0, microsecond=0)
                    self.end_date = now

    def process_status(self):
        """Update fields depending on the status of the media."""
        if self.status == Status.COMPLETED.value:
            if self.item.media_type in {MediaTypes.MOVIE.value, MediaTypes.MUSIC.value}:
                self.progress = 1
            else:
                max_progress = providers.services.get_media_metadata(
                    self.item.media_type,
                    self.item.media_id,
                    self.item.source,
                ).get("max_progress")

                if max_progress:
                    self.progress = max_progress

        self.item.fetch_releases(delay=True)

    @property
    def formatted_score(self):
        """Return as int if score is 10.0 or 0.0, otherwise show decimal."""
        if self.score is not None:
            max_score = 10
            min_score = 0
            if self.score in (max_score, min_score):
                return int(self.score)
            return self.score
        return None

    @property
    def formatted_progress(self):
        """Return the progress of the media in a formatted string."""
        return str(self.progress)

    def increase_progress(self):
        """Increase the progress of the media by one."""
        self.progress += 1
        self.save()
        logger.info("Incresed progress of %s to %s", self, self.progress)

    def decrease_progress(self):
        """Decrease the progress of the media by one."""
        self.progress -= 1
        self.save()
        logger.info("Decreased progress of %s to %s", self, self.progress)

    def mark_consumed(self):
        """Mark media as consumed, setting appropriate fields."""
        self.status = Status.COMPLETED.value
        
        # Only set end_date if not already set
        if not self.end_date:
            self.end_date = timezone.now()
        
        # Set progress to max if determinable
        if hasattr(self, 'get_max_progress'):
            self.progress = self.get_max_progress()
            
        self.save()
        return self


class BasicMedia(Media):
    """Model for basic media types."""

    objects = MediaManager()


class TV(Media):
    """Model for TV shows.

    The show is the library unit (docs/tv-tracking-contract.md, TV-001). Its viewings
    are Episode rows; app.tv_tracking records the facts below and works out the rest.
    Every new NOT NULL column has a db_default, so code from before these columns
    keeps inserting rows (TV-901).
    """

    tracker = FieldTracker()

    # Facts: stars and heart provenance (TV-501), choices (TV-005 to TV-007, TV-203,
    # TV-208), rewatch (TV-600), the earlier-episodes question (TV-107) and the
    # season-finish offers (TV-403).
    rating_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_is_independent = models.BooleanField(default=False, db_default=False)
    # "", "Planning", "In progress" (Watching), "Paused" or "Dropped".
    choice = models.CharField(max_length=20, blank=True, default="", db_default="")
    choice_at = models.DateTimeField(null=True, blank=True)
    ended_choice = models.CharField(
        max_length=20,
        blank=True,
        default="",
        db_default="",
    )
    ended_choice_at = models.DateTimeField(null=True, blank=True)
    rewatch_started_at = models.DateTimeField(null=True, blank=True)
    # Null while a rewatch is in progress means the whole show.
    rewatch_season_number = models.PositiveIntegerField(null=True, blank=True)
    earlier_question_at = models.DateTimeField(null=True, blank=True)
    # {"<season number>": "<ISO datetime offered>"}; null reads as {}.
    finish_offers = models.JSONField(null=True, blank=True)
    # True for rows that existed before this contract, and rows inserted by code that
    # doesn't know the column: never worked out under the contract yet (TV-801).
    legacy_pending = models.BooleanField(default=False, db_default=True)

    # Worked out from the facts (TV-207); see TV_STATE_CACHE_FIELD_NAMES.
    reconciled_at = models.DateTimeField(null=True, blank=True)
    # max(previous + 1, Unix milliseconds) on each change, so it never repeats (TV-705).
    state_version = models.PositiveBigIntegerField(default=0, db_default=0)
    watched_count = models.PositiveIntegerField(null=True, blank=True)
    aired_count = models.PositiveIntegerField(null=True, blank=True)
    up_next_season = models.PositiveIntegerField(null=True, blank=True)
    up_next_episode = models.PositiveIntegerField(null=True, blank=True)
    up_next_air_date = models.DateField(null=True, blank=True)
    up_next_is_new = models.BooleanField(default=False, db_default=False)
    next_air_season = models.PositiveIntegerField(null=True, blank=True)
    next_air_episode = models.PositiveIntegerField(null=True, blank=True)
    next_air_date = models.DateField(null=True, blank=True)
    finished = models.BooleanField(default=False, db_default=False)
    caught_up = models.BooleanField(default=False, db_default=False)
    last_watched_on = models.DateField(null=True, blank=True)
    last_activity_on = models.DateField(null=True, blank=True)
    last_activity_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        """Meta options for the model."""

        ordering = ["user", "item"]
        constraints = [
            models.UniqueConstraint(
                fields=["user", "item"],
                name="%(app_label)s_%(class)s_unique_item_user",
            ),
        ]
        indexes = [
            models.Index(fields=["next_air_date"], name="app_tv_next_air_date_idx"),
            models.Index(
                fields=["user", "status", "last_activity_on"],
                name="app_tv_user_status_activ_idx",
            ),
        ]

    @tracker  # postpone field reset until after the save
    def save(self, *args, **kwargs):
        """Save the show without cascading into its seasons.

        app.tv_tracking works out every status from the facts (TV-205, TV-207); the old
        cascade helpers below stay defined but uncalled until installed builds no
        longer depend on them (TV-901).
        """
        super(Media, self).save(*args, **kwargs)

        if self.tracker.has_changed("status"):
            self.item.fetch_releases(delay=True)

    @property
    def progress(self):
        """Return the total episodes watched for the TV show."""
        return sum(
            season.progress
            for season in self.seasons.all()
            if season.item.season_number != 0
        )

    @property
    def last_watched(self):
        """Return the latest watched episode in SxxExx format."""
        watched_episodes = [
            {
                "season": season.item.season_number,
                "episode": episode.item.episode_number,
                "end_date": episode.end_date,
            }
            for season in self.seasons.all()
            if hasattr(season, "episodes") and season.item.season_number != 0
            for episode in season.episodes.all()
            if episode.end_date is not None
        ]

        if not watched_episodes:
            return ""

        latest_episode = max(
            watched_episodes,
            key=lambda x: (x["end_date"], x["season"], x["episode"]),
        )

        return f"S{latest_episode['season']:02d}E{latest_episode['episode']:02d}"

    @property
    def progressed_at(self):
        """Return the date when the last episode was watched."""
        dates = [
            season.progressed_at
            for season in self.seasons.all()
            if season.progressed_at and season.item.season_number != 0
        ]
        return max(dates) if dates else None

    @property
    def start_date(self):
        """Return the date of the first episode watched."""
        dates = [
            season.start_date
            for season in self.seasons.all()
            if season.start_date and season.item.season_number != 0
        ]
        return min(dates) if dates else None

    @property
    def end_date(self):
        """Return the date of the last episode watched."""
        dates = [
            season.end_date
            for season in self.seasons.all()
            if season.end_date and season.item.season_number != 0
        ]
        return max(dates) if dates else None

    def _completed(self):
        """Create remaining seasons and episodes for a TV show."""
        from datetime import datetime
        import logging
        logger = logging.getLogger(__name__)
        
        tv_metadata = providers.services.get_media_metadata(
            self.item.media_type,
            self.item.media_id,
            self.item.source,
        )
        max_progress = tv_metadata["max_progress"]

        if not max_progress or self.progress > max_progress:
            return

        seasons_to_create = []
        seasons_to_update = []
        episodes_to_create = []
        current_date = timezone.localdate()
        tv_completed = True

        season_numbers = [
            season["season_number"]
            for season in tv_metadata["related"]["seasons"]
            if season["season_number"] != 0
        ]
        tv_with_seasons_metadata = providers.services.get_media_metadata(
            "tv_with_seasons",
            self.item.media_id,
            self.item.source,
            season_numbers,
        )
        
        now = timezone.now()
        
        for season_number in season_numbers:
            season_metadata = tv_with_seasons_metadata[f"season/{season_number}"]
            
            # Debug logging for season metadata structure
            logger.info(f"Season {season_number} metadata keys: {list(season_metadata.keys())}")
            logger.info(f"Season {season_number} details keys: {list(season_metadata.get('details', {}).keys())}")
            
            # Check if season has episodes (skip seasons with 0 episodes)
            episode_count = season_metadata.get("details", {}).get("episodes", 0)
            logger.info(f"Season {season_number} episode_count: {episode_count}")
            
            if episode_count == 0:
                logger.info(f"Skipping season {season_number} with 0 episodes")
                continue
            else:
                logger.info(f"Season {season_number} has {episode_count} episodes, processing")

            item, _ = Item.objects.get_or_create(
                media_id=self.item.media_id,
                source=self.item.source,
                media_type=MediaTypes.SEASON.value,
                season_number=season_number,
                defaults={
                    "title": self.item.title,
                    "image": season_metadata["image"],
                },
            )
            try:
                season_instance = Season.objects.get(
                    item=item,
                    user=self.user,
                )
                target_status = season_instance.get_completion_status(
                    season_metadata,
                    unreleased_only_status=Status.PLANNING.value,
                    current_date=current_date,
                )

                if season_instance.status != target_status:
                    season_instance.status = target_status
                    seasons_to_update.append(season_instance)

            except Season.DoesNotExist:
                season_instance = Season(
                    item=item,
                    score=None,
                    notes="",
                    related_tv=self,
                    user=self.user,
                )
                target_status = season_instance.get_completion_status(
                    season_metadata,
                    unreleased_only_status=Status.PLANNING.value,
                    current_date=current_date,
                )
                season_instance.status = target_status
                seasons_to_create.append(
                    season_instance,
                )

            if target_status != Status.COMPLETED.value:
                tv_completed = False

        bulk_create_with_history(seasons_to_create, Season)
        bulk_update_with_history(seasons_to_update, Season, ["status"])

        for season_instance in seasons_to_create + seasons_to_update:
            season_metadata = tv_with_seasons_metadata[
                f"season/{season_instance.item.season_number}"
            ]
            episodes_to_create.extend(
                season_instance.get_remaining_eps(
                    season_metadata,
                    current_date=current_date,
                ),
            )
        bulk_create_with_history(episodes_to_create, Episode)

        if episodes_to_create:
            created_episodes_count = len(episodes_to_create)
            episode_label = "episode" if created_episodes_count == 1 else "episodes"
            self.create_user_message(
                f"had {created_episodes_count} released {episode_label} marked "
                "as watched automatically.",
                level=UserMessageLevel.INFO,
            )

        if not tv_completed:
            self.status = Status.IN_PROGRESS.value
            bulk_update_with_history(
                [self],
                TV,
                fields=["status"],
            )
            self.create_user_message(
                "was left in progress because unreleased episodes or seasons remain.",
                level=UserMessageLevel.WARNING,
            )

    def _mark_in_progress_seasons_as_dropped(self):
        """Mark all in-progress seasons as dropped."""
        in_progress_seasons = list(
            self.seasons.filter(status=Status.IN_PROGRESS.value),
        )

        for season in in_progress_seasons:
            season.status = Status.DROPPED.value

        if in_progress_seasons:
            bulk_update_with_history(
                in_progress_seasons,
                Season,
                fields=["status"],
            )

    def _start_next_available_season(
        self,
        min_season_number=0,
    ):
        """Find the next available season to watch and set it to in-progress."""
        min_season_number = int(min_season_number or 0)
        current_date = timezone.localdate()
        existing_seasons = {
            season.item.season_number: season
            for season in self.seasons.filter(
                item__season_number__gt=min_season_number,
            ).order_by("item__season_number")
        }
        tv_metadata = providers.services.get_media_metadata(
            self.item.media_type,
            self.item.media_id,
            self.item.source,
        )
        related_seasons = tv_metadata.get("related", {}).get("seasons", [])

        season_started = False
        started_season_number = None

        for season_data in related_seasons:
            season_number = season_data["season_number"]
            if season_number <= min_season_number:
                continue

            next_unwatched_season = existing_seasons.get(season_number)
            if (
                next_unwatched_season
                and next_unwatched_season.status == Status.COMPLETED.value
            ):
                continue

            if not app.helpers.is_released_date(
                season_data.get("first_air_date"),
                current_date,
            ):
                continue

            if next_unwatched_season is None:
                item, _ = Item.objects.get_or_create(
                    media_id=self.item.media_id,
                    source=self.item.source,
                    media_type=MediaTypes.SEASON.value,
                    season_number=season_number,
                    defaults={
                        "title": self.item.title,
                        "image": season_data["image"],
                    },
                )

                next_unwatched_season = Season(
                    item=item,
                    user=self.user,
                    related_tv=self,
                    status=Status.IN_PROGRESS.value,
                )
                bulk_create_with_history([next_unwatched_season], Season)
                season_started = True
                started_season_number = season_number
                break

            if next_unwatched_season.status != Status.IN_PROGRESS.value:
                next_unwatched_season.status = Status.IN_PROGRESS.value
                bulk_update_with_history(
                    [next_unwatched_season],
                    Season,
                    fields=["status"],
                )
                season_started = True
                started_season_number = season_number
            else:
                season_started = True
            break

        if season_started and self.status != Status.IN_PROGRESS.value:
            self.status = Status.IN_PROGRESS.value
            bulk_update_with_history(
                [self],
                TV,
                fields=["status"],
            )

        if started_season_number is not None:
            self.create_user_message(
                f"Season {started_season_number} was marked as in progress "
                "automatically.",
                level=UserMessageLevel.INFO,
            )

        return season_started

    def _handle_completed_season(
        self,
        completed_season_number,
    ):
        """Start the next season, or complete the TV show if no seasons remain."""
        if self._start_next_available_season(
            completed_season_number,
        ):
            return

        incomplete_seasons_exist = (
            self.seasons.filter(
                item__season_number__gt=0,
            )
            .exclude(
                status=Status.COMPLETED.value,
            )
            .exists()
        )

        if incomplete_seasons_exist and self.status != Status.IN_PROGRESS.value:
            self.status = Status.IN_PROGRESS.value
            bulk_update_with_history(
                [self],
                TV,
                fields=["status"],
            )
            self.create_user_message(
                "remains in progress because another season is still "
                "pending or has not aired yet.",
                level=UserMessageLevel.INFO,
            )

        elif not incomplete_seasons_exist and self.status != Status.COMPLETED.value:
            self.status = Status.COMPLETED.value
            bulk_update_with_history(
                [self],
                TV,
                fields=["status"],
            )
            self.create_user_message(
                "was marked as completed automatically.",
                level=UserMessageLevel.SUCCESS,
            )


class Season(Media):
    """Model for seasons of TV shows."""

    related_tv = models.ForeignKey(
        TV,
        on_delete=models.CASCADE,
        related_name="seasons",
    )

    # The season's own stars and heart provenance (TV-501).
    rating_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_is_independent = models.BooleanField(default=False, db_default=False)

    # Worked out from the facts (TV-200, TV-205, TV-207); see
    # TV_STATE_CACHE_FIELD_NAMES. is_started is null until the show is worked out.
    is_started = models.BooleanField(null=True, blank=True)
    watched_count = models.PositiveIntegerField(null=True, blank=True)
    aired_count = models.PositiveIntegerField(null=True, blank=True)
    episode_count = models.PositiveIntegerField(null=True, blank=True)
    first_gap_episode = models.PositiveIntegerField(null=True, blank=True)
    up_next_episode = models.PositiveIntegerField(null=True, blank=True)
    next_air_date = models.DateField(null=True, blank=True)
    last_watched_on = models.DateField(null=True, blank=True)

    tracker = FieldTracker()

    class Meta:
        """Limit the uniqueness of seasons.

        Only one season per media can have the same season number.
        """

        constraints = [
            models.UniqueConstraint(
                fields=["related_tv", "item"],
                name="%(app_label)s_season_unique_tv_item",
            ),
        ]

    def __str__(self):
        """Return the title of the media and season number."""
        return f"{self.item.title} S{self.item.season_number}"

    @tracker  # postpone field reset until after the save
    def save(self, *args, **kwargs):
        """Save the season without filling episodes or changing the show.

        app.tv_tracking works out every status from the facts (TV-205, TV-207); the old
        cascade helpers stay defined but uncalled (TV-901).
        """
        # if related_tv is not set
        if self.related_tv_id is None:
            self.related_tv = self.get_tv()

        super(Media, self).save(*args, **kwargs)

        if self.tracker.has_changed("status"):
            self.item.fetch_releases(delay=True)

    def _get_latest_watched_episode_number(self):
        """Return the highest watched episode number for the season."""
        if self.pk is None:
            return 0

        latest_watched_ep_num = Episode.objects.filter(related_season=self).aggregate(
            latest_watched_ep_num=Max("item__episode_number"),
        )["latest_watched_ep_num"]

        return latest_watched_ep_num or 0

    def get_completion_status(
        self,
        season_metadata,
        unreleased_only_status,
        current_date,
    ):
        """Return the season status after completing all already released episodes."""
        latest_watched_ep_num = self._get_latest_watched_episode_number()
        released_remaining_exists = False
        unreleased_remaining_exists = False

        for episode in season_metadata["episodes"]:
            if episode["episode_number"] <= latest_watched_ep_num:
                continue

            if app.helpers.is_released_date(episode.get("air_date"), current_date):
                released_remaining_exists = True
            else:
                unreleased_remaining_exists = True

        if not unreleased_remaining_exists:
            return Status.COMPLETED.value

        if latest_watched_ep_num > 0 or released_remaining_exists:
            return Status.IN_PROGRESS.value

        return unreleased_only_status

    @property
    def progress(self):
        """Return the current episode number of the season."""
        episodes = self.episodes.all()
        if not episodes:
            return 0

        if self.status == Status.IN_PROGRESS.value:
            # Sort by most recently watched, then by episode number
            sorted_episodes = sorted(
                episodes,
                key=lambda e: (
                    e.end_date is not None,
                    e.end_date.timestamp() if e.end_date else 0,
                    e.item.episode_number,
                ),
                reverse=True,
            )
        else:
            # Default sorting by episode_number
            sorted_episodes = sorted(
                episodes,
                key=lambda e: -e.item.episode_number,
            )

        return sorted_episodes[0].item.episode_number

    @property
    def progressed_at(self):
        """Return the date when the last episode was watched."""
        dates = [
            episode.end_date
            for episode in self.episodes.all()
            if episode.end_date is not None
        ]
        return max(dates) if dates else None

    @property
    def start_date(self):
        """Return the date of the first episode watched."""
        dates = [
            episode.end_date
            for episode in self.episodes.all()
            if episode.end_date is not None
        ]
        return min(dates) if dates else None

    @property
    def end_date(self):
        """Return the date of the last episode watched."""
        dates = [
            episode.end_date
            for episode in self.episodes.all()
            if episode.end_date is not None
        ]
        return max(dates) if dates else None

    def increase_progress(self):
        """Watch the next episode of the season."""
        season_metadata = providers.services.get_media_metadata(
            MediaTypes.SEASON.value,
            self.item.media_id,
            self.item.source,
            [self.item.season_number],
        )
        episodes = season_metadata["episodes"]

        if self.progress == 0:
            # start watching from the first episode
            next_episode_number = episodes[0]["episode_number"]
        else:
            next_episode_number = providers.tmdb.find_next_episode(
                self.progress,
                episodes,
            )

        now = timezone.now().replace(second=0, microsecond=0)

        if next_episode_number:
            self.watch(next_episode_number, now)
        else:
            logger.info("No more episodes to watch.")

    def watch(self, episode_number, end_date):
        """Create or add a repeat to an episode of the season."""
        item = self.get_episode_item(episode_number)

        episode = Episode.objects.create(
            related_season=self,
            item=item,
            end_date=end_date,
        )
        logger.info(
            "%s created successfully.",
            episode,
        )

    def decrease_progress(self):
        """Unwatch the current episode of the season."""
        self.unwatch(self.progress)

    def unwatch(self, episode_number):
        """Unwatch the episode instance."""
        item = self.get_episode_item(episode_number)

        episodes = Episode.objects.filter(
            related_season=self,
            item=item,
        ).order_by("-end_date")

        episode = episodes.first()

        if episode is None:
            logger.warning(
                "Episode %s does not exist.",
                self.item,
            )
            return

        # Get count before deletion for logging
        remaining_count = episodes.count() - 1

        episode.delete()
        logger.info(
            "Deleted %s S%02dE%02d (%d remaining instances)",
            self.item.title,
            self.item.season_number,
            episode_number,
            remaining_count,
        )

    def get_tv(self):
        """Get related TV instance for a season and create it if it doesn't exist."""
        try:
            tv = TV.objects.get(
                item__media_id=self.item.media_id,
                item__media_type=MediaTypes.TV.value,
                item__season_number=None,
                item__source=self.item.source,
                user=self.user,
            )
        except TV.DoesNotExist:
            tv_metadata = providers.services.get_media_metadata(
                MediaTypes.TV.value,
                self.item.media_id,
                self.item.source,
            )

            # creating tv with multiple seasons from a completed season
            if (
                self.status == Status.COMPLETED.value
                and tv_metadata["details"]["seasons"] > 1
            ):
                status = Status.IN_PROGRESS.value
            else:
                status = self.status

            item, _ = Item.objects.get_or_create(
                media_id=self.item.media_id,
                source=Sources.TMDB.value,
                media_type=MediaTypes.TV.value,
                defaults={
                    "title": tv_metadata["title"],
                    "image": tv_metadata["image"],
                },
            )

            tv = TV(
                item=item,
                score=None,
                status=status,
                notes="",
                user=self.user,
            )

            # save_base to avoid custom save method
            TV.save_base(tv)

            logger.info("%s did not exist, it was created successfully.", tv)

        return tv

    def get_remaining_eps(
        self,
        season_metadata,
        current_date,
    ):
        """Return episodes needed to complete a season."""
        episodes_list = season_metadata.get("episodes")
        if episodes_list is None:
            return []
        
        if not isinstance(episodes_list, (list, tuple)):
            return []
        
        latest_watched_ep_num = self._get_latest_watched_episode_number()
        episodes_to_create = []

        # Calculate current time once before the loop
        now = timezone.now().replace(second=0, microsecond=0)

        # Create Episode objects for the remaining episodes
        for i, episode in enumerate(reversed(episodes_list)):
            if not isinstance(episode, dict):
                continue
                
            episode_number = episode.get("episode_number")
            if episode_number is None:
                continue
                
            if episode_number <= latest_watched_ep_num:
                break

            if not app.helpers.is_released_date(
                episode.get("air_date"),
                current_date,
            ):
                continue

            item = self.get_episode_item(episode_number, season_metadata)

            # Resolve end_date based on user preference
            end_date = self.user.resolve_watch_date(now, episode.get("air_date"))

            episode_db = Episode(
                related_season=self,
                item=item,
                end_date=end_date,
            )
            episodes_to_create.append(episode_db)

        return episodes_to_create

    def get_episode_item(self, episode_number, season_metadata=None):
        """Get the episode item instance, create it if it doesn't exist."""
        if not season_metadata:
            season_metadata = providers.services.get_media_metadata(
                MediaTypes.SEASON.value,
                self.item.media_id,
                self.item.source,
                [self.item.season_number],
            )

        image = settings.IMG_NONE
        title = self.item.title
        for episode in season_metadata["episodes"]:
            if episode["episode_number"] == int(episode_number):
                title = (
                    episode.get("title")
                    or episode.get("name")
                    or episode.get("episode_title")
                    or title
                )
                if episode.get("still_path"):
                    image = (
                        f"https://image.tmdb.org/t/p/original{episode['still_path']}"
                    )
                elif episode.get("image"):
                    # for manual seasons
                    image = episode["image"]
                break

        item, _ = Item.objects.get_or_create(
            media_id=self.item.media_id,
            source=self.item.source,
            media_type=MediaTypes.EPISODE.value,
            season_number=self.item.season_number,
            episode_number=episode_number,
            defaults={
                "title": title,
                "image": image,
            },
        )

        return item


class Episode(models.Model):
    """One viewing of one episode (the contract's Viewing term).

    Saving or deleting a row works nothing out by itself: app.tv_tracking records
    viewings and works out the season and show (TV-205, TV-207). The old status
    helper below stays defined but uncalled (TV-901).
    """

    class Kind(models.TextChoices):
        """Where a viewing came from."""

        # A tap, a webhook watch or an imported play; a claimed tick keeps this kind
        # and gets diary_entry (TV-100, TV-402).
        TICK = "tick", "Tick"
        # An episode log's own added viewing (TV-402).
        LOG = "log", "Log"
        # An undated viewing a log (diary_entry set) or a mark (diary_entry null)
        # added (TV-301).
        FILL = "fill", "Fill"

    history = HistoricalRecords(
        cascade_delete_history=True,
        excluded_fields=["item", "related_season", "created_at"],
    )

    created_at = models.DateTimeField(auto_now_add=True)
    item = models.ForeignKey(Item, on_delete=models.CASCADE)
    related_season = models.ForeignKey(
        Season,
        on_delete=models.CASCADE,
        related_name="episodes",
    )
    end_date = models.DateTimeField(null=True, blank=True)
    # Existing rows, and rows code from before this column inserts, are ticks.
    kind = models.CharField(
        max_length=8,
        choices=Kind,
        default=Kind.TICK,
        db_default="tick",
    )
    # The log this viewing belongs to: its own viewing or one of its fills. RESTRICT
    # makes deleting a log anywhere but app.tv_tracking fail loudly instead of turning
    # its fills into a mark's (TV-301, TV-406).
    diary_entry = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.RESTRICT,
        related_name="tv_viewings",
    )
    # The viewing's day on the user's calendar; null for fills (TV-100, TV-301).
    watched_on = models.DateField(null=True, blank=True)

    class Meta:
        """Meta options for the model."""

        ordering = [
            "related_season",
            "item__episode_number",
            "-end_date",
            "-created_at",
        ]
        indexes = [
            models.Index(
                fields=["related_season", "item", "created_at"],
                name="app_ep_season_item_created_idx",
            ),
        ]

    def __str__(self):
        """Return the season and episode number."""
        return self.item.__str__()

    def _update_parent_statuses_after_delete(self, season, tv, deleted_episode_number):
        """Move completed parents back to in progress after unwatching progress."""
        season.refresh_from_db()
        tv.refresh_from_db()

        if (
            season.status == Status.COMPLETED.value
            and season.progress < deleted_episode_number
        ):
            season.status = Status.IN_PROGRESS.value
            bulk_update_with_history(
                [season],
                Season,
                fields=["status"],
                default_user=season.user,
            )

        if (
            season.status != Status.COMPLETED.value
            and tv.status == Status.COMPLETED.value
        ):
            tv.status = Status.IN_PROGRESS.value
            bulk_update_with_history(
                [tv],
                TV,
                fields=["status"],
                default_user=season.user,
            )


class TVListing(models.Model):
    """Stored copy of a show's provider episode lists (TV-103).

    app.tv_listing keeps it up to date and uses it when the provider can't be reached.
    Never written for manual shows, which are read live from their Items.
    """

    # The show's tv Item.
    item = models.OneToOneField(
        Item,
        on_delete=models.CASCADE,
        related_name="tv_listing",
    )
    # Seasons the provider lists now, Specials (0) included.
    season_numbers = models.JSONField(default=list)
    # {"1": {"air_date": "2024-01-05", "fetched_at": "<ISO>",
    #        "episodes": [[1, "2024-01-05", "Pilot", "https://...jpg"], ...]}}.
    # A season without "episodes" has only its provider summary, not its list.
    seasons = models.JSONField(default=dict)
    # {"season_number": 3, "episode_number": 1, "air_date": "2027-03-12"}.
    next_episode_to_air = models.JSONField(null=True, blank=True)
    # The provider reports the show as returning ("Returning Series").
    returning = models.BooleanField(default=False)
    # Stored copies come from a provider that gives air dates, so this stays True;
    # only manual shows (never stored) count every listed episode as aired (TV-103).
    any_air_dates = models.BooleanField(default=True)
    # When the show-level part (season_numbers, next_episode_to_air, returning) was
    # last fetched.
    fetched_at = models.DateTimeField(null=True, blank=True)

    def __str__(self):
        """Return the show's title."""
        return f"Listing for {self.item}"


class TVMutation(models.Model):
    """At-most-once record of a TV or anime write that carried a mutation ID (TV-705)."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    mutation_id = models.UUIDField()
    action = models.CharField(max_length=32)
    show_item = models.ForeignKey(
        Item,
        on_delete=models.CASCADE,
        related_name="+",
    )
    diary_entry = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    # {changed, season_number, episode_number, finished, earlier_unwatched,
    #  diary_entry_id}
    result = models.JSONField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        """Meta options for the model."""

        constraints = [
            models.UniqueConstraint(
                fields=["user", "mutation_id"],
                name="app_tvmutation_unique_user_mutation",
            ),
        ]

    def __str__(self):
        """Return the action and mutation ID."""
        return f"{self.action} {self.mutation_id}"


class DiaryMutation(models.Model):
    """At-most-once record of a film, album or book log that carried a mutation ID.

    The unique row is claimed in the log's own transaction (api.services.log_once), and
    the fingerprint ties the ID to the request it saved. No database constraint on its
    links: code from before this table can still delete a log or an account after a
    rollback, and a row whose log is gone reads as a deleted log.
    """

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, db_constraint=False)
    operation = models.CharField(max_length=32)
    mutation_id = models.UUIDField()
    fingerprint = models.CharField(max_length=64)
    diary_entry = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
        db_constraint=False,
    )
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        """Meta options for the model."""

        constraints = [
            models.UniqueConstraint(
                fields=["user", "operation", "mutation_id"],
                name="app_diarymutation_unique_user_operation_mutation",
            ),
        ]

    def __str__(self):
        """Return the operation and mutation ID."""
        return f"{self.operation} {self.mutation_id}"


class SeriesMedia(Media):
    """A manga or comic: a book counted in chapters or issues (app.series_tracking).

    One row per user and series. `progress` is the current place; an attempt holds it
    while one is under way. A status change still refreshes the calendar, as it always
    did; nothing else happens on save: reaching the total never finishes a read (MC-100).

    Every NOT NULL column has a database default, so code from before these columns keeps
    saving these rows and their history after a rollback (MC-500).
    """

    completed_manually = models.BooleanField(default=False, db_default=False)
    rating_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_is_independent = models.BooleanField(default=False, db_default=False)
    undated_read_previous_tracked = models.BooleanField(default=False, db_default=False)
    undated_read_previous_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    undated_read_previous_override = models.BooleanField(default=False, db_default=False)
    # The number a mark replaced, which an imported row can hold with no attempt.
    undated_read_previous_place = models.PositiveIntegerField(default=0, db_default=0)
    read_override_active = models.BooleanField(default=False, db_default=False)
    read_override_previous_tracked = models.BooleanField(default=False, db_default=False)
    read_override_previous_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    read_override_previous_place = models.PositiveIntegerField(default=0, db_default=0)

    class Meta(Media.Meta):
        """Meta options for the model."""

        abstract = True
        constraints = [
            models.UniqueConstraint(
                fields=["user", "item"],
                name="%(app_label)s_%(class)s_unique_item_user",
            ),
        ]

    # Set by series_tracking on a row just inserted in this transaction: the insert's job
    # runs after the commit and sees the final status, so that write needs no second one.
    calendar_job_queued = False

    def _save_series(self, *args, **kwargs):
        status_changed = self.tracker.has_changed("status") and not self.calendar_job_queued
        super(Media, self).save(*args, **kwargs)
        if status_changed:
            transaction.on_commit(lambda: self.item.fetch_releases(delay=True), robust=True)

    def mark_consumed(self):
        """Route compatibility callers through the series rules (BK-102)."""
        from app.series_tracking import mark_read

        return mark_read(self.user, self.item)

    def increase_progress(self):
        """Move the current attempt's place on by one."""
        return self._move_place(self.progress + 1)

    def decrease_progress(self):
        """Move the current attempt's place back by one."""
        return self._move_place(max(self.progress - 1, 0))

    def _move_place(self, place):
        from app.series_tracking import update_progress

        update_progress(self.user, self.item, value=place)
        self.refresh_from_db()


class Manga(SeriesMedia):
    """Model for manga."""

    tracker = FieldTracker()
    current_attempt = models.ForeignKey(
        "MangaAttempt",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    undated_read_previous_attempt = models.ForeignKey(
        "MangaAttempt",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    read_override_previous_attempt = models.ForeignKey(
        "MangaAttempt",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )

    @tracker  # postpone field reset until after the save
    def save(self, *args, **kwargs):
        """Save without finishing anything by itself (MC-100)."""
        self._save_series(*args, **kwargs)


class Anime(Media):
    """One person's tracking record of one anime title (docs/anime-tracking-contract.md).

    `progress` is always the distinct aired episodes watched in the current pass
    (AN-102). AnimeViewing rows are the facts; app.anime_tracking records them and works
    out the rest. Every NOT NULL column added for the contract has a database default,
    so code from before them keeps saving these rows and their history (AN-901).
    """

    tracker = FieldTracker()

    # Facts: stars and heart provenance (TV-501), choices (TV-005 to TV-007, TV-203,
    # TV-208), the rewatch and its pass (AN-600), the earlier-episodes question (TV-107)
    # and the pass whose log screen has opened (AN-203). No database constraint on the
    # sources: code from before them can still delete a log after a rollback (AN-901).
    rating_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
        db_constraint=False,
    )
    like_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
        db_constraint=False,
    )
    like_is_independent = models.BooleanField(default=False, db_default=False)
    # "", "Planning", "In progress" (Watching), "Paused" or "Dropped".
    choice = models.CharField(max_length=20, blank=True, default="", db_default="")
    choice_at = models.DateTimeField(null=True, blank=True)
    ended_choice = models.CharField(max_length=20, blank=True, default="", db_default="")
    ended_choice_at = models.DateTimeField(null=True, blank=True)
    # Set while a rewatch is in progress; pass_number is then the rewatch's own.
    rewatch_started_at = models.DateTimeField(null=True, blank=True)
    # The pass new viewings and logs belong to; a rewatch starts the next one.
    pass_number = models.PositiveIntegerField(default=1, db_default=1)
    earlier_question_at = models.DateTimeField(null=True, blank=True)
    log_offered_pass = models.PositiveIntegerField(null=True, blank=True)
    # Set when the total a manual title keeps as its aired_count is a number its owner
    # wrote or a file gave: no undo erases that (AN-100).
    total_is_written = models.BooleanField(default=False, db_default=False)

    # Worked out from the facts (TV-207); see TV_STATE_CACHE_FIELD_NAMES. A row with no
    # reconciled_at has never been worked out: its stored numbers become facts at the
    # user's first write (AN-902).
    reconciled_at = models.DateTimeField(null=True, blank=True)
    state_version = models.PositiveBigIntegerField(default=0, db_default=0)
    watched_count = models.PositiveIntegerField(null=True, blank=True)
    aired_count = models.PositiveIntegerField(null=True, blank=True)
    up_next_episode = models.PositiveIntegerField(null=True, blank=True)
    up_next_air_date = models.DateField(null=True, blank=True)
    up_next_is_new = models.BooleanField(default=False, db_default=False)
    next_air_episode = models.PositiveIntegerField(null=True, blank=True)
    next_air_date = models.DateField(null=True, blank=True)
    first_gap_episode = models.PositiveIntegerField(null=True, blank=True)
    finished = models.BooleanField(default=False, db_default=False)
    caught_up = models.BooleanField(default=False, db_default=False)
    last_watched_on = models.DateField(null=True, blank=True)
    last_activity_on = models.DateField(null=True, blank=True)
    last_activity_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        """Meta options for the model."""

        ordering = ["user", "item", "-created_at"]
        constraints = [
            models.UniqueConstraint(
                fields=["user", "item"],
                name="%(app_label)s_%(class)s_unique_item_user",
            ),
        ]
        indexes = [
            models.Index(fields=["next_air_date"], name="app_anime_next_air_date_idx"),
            models.Index(
                fields=["user", "status", "last_activity_on"],
                name="app_anime_user_status_idx",
            ),
        ]

    def mark_consumed(self):
        """Route compatibility callers through the anime rules (AN-300)."""
        from app.anime_tracking import WEB, mark_watched

        mark_watched(self.user, self.item, entry_point=WEB)
        self.refresh_from_db()
        return self

    def increase_progress(self):
        """A progress number means ticks: tick the next unwatched episode (AN-900)."""
        self._move_progress(self.progress + 1)

    def decrease_progress(self):
        """A progress number means ticks: remove the latest unlogged viewing (AN-900)."""
        self._move_progress(max(self.progress - 1, 0))

    def _move_progress(self, count):
        from app.anime_tracking import WEB, write_progress

        write_progress(self.user, self.item, count, entry_point=WEB)
        if type(self).objects.filter(pk=self.pk).exists():
            self.refresh_from_db()


class AnimeMark(models.Model):
    """One mark: undated fills made by one action (AN-300, TV-301).

    It ends when its last fill goes, and an ended mark counts for nothing.
    """

    class Origin(models.TextChoices):
        """What made the mark."""

        EYE = "eye", "Eye"
        UP_TO = "up_to", "Mark watched up to here"
        EARLIER = "earlier", "Earlier-episodes question"
        OPINION = "opinion", "Stars or a heart"
        IMPORT = "import", "Import"
        STORED = "stored", "Stored number"

    # No database constraint: code from before this table can still delete the tracking
    # row after a rollback, and a mark with no row is never read (AN-901).
    anime = models.ForeignKey(Anime, on_delete=models.CASCADE, related_name="marks", db_constraint=False)
    origin = models.CharField(max_length=8, choices=Origin, default=Origin.EYE, db_default="eye")
    pass_number = models.PositiveIntegerField(default=1, db_default=1)
    created_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        """Return the mark's origin and title."""
        return f"{self.origin} mark of anime row {self.anime_id}"


class AnimeViewing(models.Model):
    """One watching of one episode (the contract's Viewing term).

    A tick is dated: watched_on is its day on the user's calendar and watched_at its
    moment. A fill is undated and belongs to the mark or log that made it (AN-400,
    TV-301). A log can take over a single's fill and give it back when it goes, so a fill
    can name both; while it has a log, it is the log's.
    """

    class Kind(models.TextChoices):
        """Where a viewing came from."""

        # A tap or a webhook watch (AN-801).
        TICK = "tick", "Tick"
        # An undated viewing a log or a mark added.
        FILL = "fill", "Fill"

    # No database constraints on anime and diary_entry: code from before this table can
    # still delete a tracking row or a log after a rollback. A viewing with no row is never
    # read, and one whose log is gone reads as undated (AN-901).
    anime = models.ForeignKey(Anime, on_delete=models.CASCADE, related_name="viewings", db_constraint=False)
    episode_number = models.PositiveIntegerField()
    kind = models.CharField(max_length=8, choices=Kind, default=Kind.TICK, db_default="tick")
    pass_number = models.PositiveIntegerField(default=1, db_default=1)
    watched_on = models.DateField(null=True, blank=True)
    watched_at = models.DateTimeField(null=True, blank=True)
    mark = models.ForeignKey(
        AnimeMark,
        null=True,
        blank=True,
        on_delete=models.CASCADE,
        related_name="fills",
    )
    # RESTRICT makes deleting a log anywhere but app.anime_tracking fail loudly instead
    # of leaving its fills behind (TV-406).
    diary_entry = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.RESTRICT,
        related_name="anime_viewings",
        db_constraint=False,
    )
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        """Meta options for the model."""

        ordering = ["anime", "episode_number", "created_at", "id"]
        indexes = [
            models.Index(
                fields=["anime", "episode_number", "created_at"],
                name="app_animeview_ep_created_idx",
            ),
            models.Index(fields=["watched_on"], name="app_animeview_watched_on_idx"),
        ]

    def __str__(self):
        """Return the episode number."""
        return f"E{self.episode_number} of anime row {self.anime_id}"


class AnimeListing(models.Model):
    """Stored copy of a title's total, aired count, next episode and rows (AN-100).

    app.anime_listing keeps it up to date and uses it when a provider can't be reached.
    It is what every row and count reads, so no page ever waits for AniList.
    """

    # No database constraint: code from before this table can still delete a title after a
    # rollback (AN-901).
    item = models.OneToOneField(Item, on_delete=models.CASCADE, related_name="anime_listing", db_constraint=False)
    # The episode count MAL lists; null when it lists none.
    total = models.PositiveIntegerField(null=True, blank=True)
    # MAL's status as the app shows it: "Finished", "Airing" or "Upcoming". Blank until
    # MAL has been read; until then the row counts as no copy (AN-100).
    provider_status = models.CharField(max_length=20, blank=True, default="", db_default="")
    # MAL's format, such as "TV" or "Movie".
    media_format = models.CharField(max_length=20, blank=True, default="", db_default="")
    premiere_date = models.DateField(null=True, blank=True)
    # The next episode AniList names and when it airs.
    next_episode = models.PositiveIntegerField(null=True, blank=True)
    next_air_at = models.DateTimeField(null=True, blank=True)
    # [[number, title, image URL, airing time as Unix seconds], ...] in number order,
    # holding only the episodes AniList says something about.
    rows = models.JSONField(default=list, db_default=[])
    # The title after this one in MAL's series order (AN-500): {"media_id", "source",
    # "media_type", "title", "display_title", "image", "release_date"}, or null for none.
    next_title = models.JSONField(null=True, blank=True)
    series_checked_at = models.DateTimeField(null=True, blank=True)
    # When MAL's numbers and AniList's rows were last read.
    fetched_at = models.DateTimeField(null=True, blank=True)
    rows_fetched_at = models.DateTimeField(null=True, blank=True)
    # After a failed fetch, no page tries again before this.
    retry_after = models.DateTimeField(null=True, blank=True)

    def __str__(self):
        """Return the title."""
        return f"Listing for {self.item}"


class Movie(Media):
    """Model for movies."""

    liked = models.BooleanField(default=False)
    direct_consumption = models.BooleanField(default=False)
    like_is_independent = models.BooleanField(default=False)
    rating_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )

    tracker = FieldTracker()

    class Meta:
        ordering = ["user", "item", "-created_at"]
        constraints = [
            UniqueConstraint(
                fields=["user", "item"],
                name="app_movie_unique_user_item",
            ),
        ]


class GameManager(MediaManager):
    """Expose the current row while retaining ambiguous legacy duplicates."""

    def get_queryset(self):
        return super().get_queryset().filter(legacy_archived=False)


class Game(Media):
    """Canonical game status; progress belongs to individual playthroughs."""

    tracker = FieldTracker()
    objects = GameManager()
    all_objects = models.Manager()
    legacy_archived = models.BooleanField(default=False)
    current_session = models.ForeignKey("GameSession", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    completed_manually = models.BooleanField(default=False)
    rating_source = models.ForeignKey("DiaryEntry", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    like_source = models.ForeignKey("DiaryEntry", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    like_is_independent = models.BooleanField(default=False)
    status_history = models.JSONField(default=list, blank=True)
    imported_lifetime_minutes = models.PositiveIntegerField(null=True, blank=True)
    imported_lifetime_source = models.CharField(max_length=50, blank=True, default="")

    class Meta:
        ordering = ["user", "item", "-created_at"]
        base_manager_name = "all_objects"
        default_manager_name = "objects"
        constraints = [
            UniqueConstraint(fields=["user", "item"], condition=Q(legacy_archived=False), name="app_game_unique_current_tracking"),
        ]

    @property
    def formatted_progress(self):
        """Keep the legacy display usable without treating unknown as zero."""
        if self.current_session_id:
            minutes = self.current_session.total_minutes
            return app.helpers.minutes_to_hhmm(minutes) if minutes is not None else ""
        return ""

    @tracker
    def save(self, *args, **kwargs):
        """Save explicit state without inventing dates or completion progress."""
        status_changed = self.tracker.has_changed("status")
        super(Media, self).save(*args, **kwargs)
        if status_changed:
            self.item.fetch_releases(delay=True)

    def mark_consumed(self):
        """Route compatibility callers through the game completion rules."""
        from app.game_tracking import mark_completed

        return mark_completed(self.user, self.item)


class GameSession(models.Model):
    """One playthrough, its optional totals, and completion-field provenance."""

    class Origin(models.TextChoices):
        LIVE = "live", "Tracked playthrough"
        DIRECT_LOG = "direct_log", "Direct completion"

    related_game = models.ForeignKey(Game, on_delete=models.CASCADE, related_name="playthroughs")
    created_at = models.DateTimeField(auto_now_add=True)
    status = models.CharField(max_length=20, choices=Status)
    origin = models.CharField(max_length=20, choices=Origin, default=Origin.LIVE)
    start_date = models.DateField(null=True, blank=True)
    end_date = models.DateField(null=True, blank=True)
    total_minutes = models.PositiveIntegerField(null=True, blank=True)
    percentage = models.PositiveSmallIntegerField(null=True, blank=True, validators=[MaxValueValidator(100)])
    percentage_exact = models.DecimalField(max_digits=5, decimal_places=2, null=True, blank=True, validators=[MinValueValidator(0), MaxValueValidator(100)])
    first_progress_on = models.DateField(null=True, blank=True)
    minutes_updated_on = models.DateField(null=True, blank=True)
    percentage_updated_on = models.DateField(null=True, blank=True)
    minutes_linked = models.BooleanField(default=False)
    percentage_linked = models.BooleanField(default=False)
    completion_diary_entry = models.OneToOneField("DiaryEntry", null=True, blank=True, on_delete=models.SET_NULL, related_name="game_playthrough")
    mutation_id = models.UUIDField(null=True, blank=True)
    completion_mutation_id = models.UUIDField(null=True, blank=True)

    class Meta:
        ordering = ["related_game", "-created_at", "-id"]
        constraints = [
            UniqueConstraint(fields=["related_game"], condition=Q(status__in=[Status.IN_PROGRESS.value, Status.PAUSED.value]), name="app_game_one_open_playthrough"),
            UniqueConstraint(fields=["related_game", "mutation_id"], condition=Q(mutation_id__isnull=False), name="app_game_unique_start_mutation"),
            UniqueConstraint(fields=["related_game", "completion_mutation_id"], condition=Q(completion_mutation_id__isnull=False), name="app_game_unique_log_mutation"),
            CheckConstraint(condition=Q(percentage__isnull=True) | Q(percentage__lte=100), name="app_game_percentage_range"),
            CheckConstraint(condition=Q(percentage_exact__isnull=True) | Q(percentage_exact__gte=0, percentage_exact__lte=100), name="app_game_percentage_exact_range"),
            CheckConstraint(condition=Q(start_date__isnull=True) | Q(end_date__isnull=True) | Q(end_date__gte=F("start_date")), name="app_game_dates_ordered"),
            CheckConstraint(condition=~Q(origin="live") | Q(start_date__isnull=False), name="app_game_live_start_required"),
        ]

    def __str__(self):
        return f"{self.related_game.item.title} — playthrough {self.pk}"

    @property
    def completion(self):
        """Return the percent as entered, whole or with up to two decimals.

        Code from before `percentage_exact` writes only `percentage`, so the exact value
        counts only while the two agree.
        """
        exact = self.percentage_exact
        if exact is not None and self.percentage == int(exact):
            return exact
        return self.percentage

    def set_completion(self, value):
        """Store a percent: `percentage` rounded down, `percentage_exact` as entered."""
        self.percentage = None if value is None else int(value)
        self.percentage_exact = value


class Book(Media):
    """Model for books."""

    tracker = FieldTracker()
    current_session = models.ForeignKey(
        "BookSession",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    completion_diary_entry = models.OneToOneField(
        'DiaryEntry',
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name='completed_book',
    )
    completed_manually = models.BooleanField(default=False)
    rating_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_is_independent = models.BooleanField(default=False)
    undated_read_previous_tracked = models.BooleanField(default=False)
    undated_read_previous_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    undated_read_previous_session = models.ForeignKey(
        "BookSession",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    undated_read_previous_override = models.BooleanField(default=False)
    read_override_active = models.BooleanField(default=False)
    read_override_previous_tracked = models.BooleanField(default=False)
    read_override_previous_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    read_override_previous_session = models.ForeignKey(
        "BookSession",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )

    class Meta:
        """Meta options for the model."""

        ordering = ["user", "item"]
        constraints = [
            models.UniqueConstraint(
                fields=["user", "item"],
                name="%(app_label)s_%(class)s_unique_item_user",
            ),
        ]

    @tracker  # postpone field reset until after the save
    def save(self, *args, **kwargs):
        """Save book fields without implicitly inventing journey history."""
        super(Media, self).save(*args, **kwargs)

    def _invalidate_progress_cache(self):
        """Clear any cached progress snapshot."""
        if hasattr(self, "_progress_snapshot"):
            delattr(self, "_progress_snapshot")

    def log_reading_session(self, progress_type, progress_value, notes=""):
        """Compatibility wrapper around the authoritative book service."""
        from app.book_tracking import update_progress

        return update_progress(
            self.user,
            self.item,
            progress_type=progress_type,
            value=progress_value,
            notes=notes,
        ).current_session

    @property
    def edition_pages(self):
        """The length this reader gave their own copy, or None (BE-001)."""
        if "_edition_pages" not in self.__dict__:
            prime_edition_pages([self])
        return self._edition_pages

    @property
    def total_pages(self):
        """The length this reader's pages are out of: their own copy's, else the book's."""
        return self.edition_pages or self.item.total_pages

    def session_pages(self, session):
        """Return the length a journey's pages are out of.

        A finished read keeps the length on its log (STAT-201), and a stopped one that
        went past the end of the copy held now ends at its own last page (BE-003).
        """
        total = self.total_pages
        if session.pages_read is None or session.pages_read == total:
            return total
        if session.status == Status.COMPLETED.value and session.completion_diary_entry_id:
            snapshot = session.completion_diary_entry.progress_snapshot or {}
            return (snapshot.get("max") if snapshot.get("kind") == "pages" else None) or total
        if session.status == Status.DROPPED.value and total:
            return max(total, session.pages_read)
        return total

    def get_max_progress(self):
        """Return total pages for the book."""
        return self.total_pages

    def _get_progress_snapshot(self):
        """Return the latest reading progress snapshot."""
        if hasattr(self, "_progress_snapshot"):
            return self._progress_snapshot

        session = self.current_session
        if session is None:
            session = self.reading_sessions.filter(
                status__in=[Status.IN_PROGRESS.value, Status.PAUSED.value],
            ).order_by("-created_at", "-id").first()

        if session is None:
            snapshot = None
        else:
            total_pages = self.session_pages(session) or None
            pages = session.pages_read
            percentage = session.percentage_read

            if percentage is not None:
                percentage = float(percentage)
                percentage = max(0.0, min(percentage, 100.0))

            if pages is None and percentage is not None and total_pages:
                pages = int(round((percentage / 100) * total_pages))

            if percentage is None and pages is not None and total_pages:
                percentage = (pages / total_pages) * 100
                percentage = max(0.0, min(percentage, 100.0))

            snapshot = SimpleNamespace(
                session=session,
                pages=pages,
                total_pages=total_pages,
                percentage=percentage,
                has_pages=pages is not None,
                has_percentage=percentage is not None,
            )

        self._progress_snapshot = snapshot
        return snapshot

    @property
    def progress_snapshot(self):
        """Cached snapshot of the latest reading progress."""
        return self._get_progress_snapshot()

    @property
    def has_progress(self):
        """Return whether any progress data is available."""
        snapshot = self.progress_snapshot
        return bool(snapshot and (snapshot.has_pages or snapshot.has_percentage))


class BookSession(models.Model):
    """Model for reading sessions of a book."""

    class Origin(models.TextChoices):
        LIVE = "live", "Live journey"
        DIRECT_LOG = "direct_log", "Direct log"
        LEGACY = "legacy", "Legacy"

    history = HistoricalRecords(
        cascade_delete_history=True,
        excluded_fields=["related_book", "created_at"],
    )

    created_at = models.DateTimeField(auto_now_add=True)
    related_book = models.ForeignKey(
        Book,
        on_delete=models.CASCADE,
        related_name="reading_sessions",
    )
    pages_read = models.PositiveIntegerField(null=True, blank=True)
    percentage_read = models.DecimalField(
        max_digits=5,
        decimal_places=2,
        null=True,
        blank=True,
        validators=[
            MinValueValidator(0),
            MaxValueValidator(100),
        ],
    )
    status = models.CharField(
        max_length=20,
        choices=Status.choices,
        default=Status.IN_PROGRESS.value,
    )
    start_date = models.DateTimeField(null=True, blank=True)
    end_date = models.DateTimeField(null=True, blank=True)
    notes = models.TextField(blank=True, default="")
    progressed_on = models.DateField(null=True, blank=True)
    origin = models.CharField(
        max_length=20,
        choices=Origin,
        default=Origin.LIVE,
    )
    completion_diary_entry = models.OneToOneField(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="book_journey",
    )
    previous_tracked = models.BooleanField(default=False)
    previous_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    previous_session = models.ForeignKey(
        "self",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="next_sessions",
    )
    previous_read_override = models.BooleanField(default=False)
    pre_completion_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    pre_completion_progress = models.JSONField(null=True, blank=True)
    mutation_id = models.UUIDField(null=True, blank=True)

    class Meta:
        """Meta options for the model."""

        ordering = [
            "related_book",
            "-end_date",
            "-created_at",
        ]
        constraints = [
            UniqueConstraint(
                fields=["related_book"],
                condition=Q(
                    status__in=[Status.IN_PROGRESS.value, Status.PAUSED.value],
                ),
                name="app_booksession_one_open_journey",
            ),
            UniqueConstraint(
                fields=["related_book", "mutation_id"],
                condition=Q(mutation_id__isnull=False),
                name="app_booksession_unique_mutation",
            ),
            CheckConstraint(
                condition=Q(start_date__isnull=True)
                | Q(end_date__isnull=True)
                | Q(end_date__gte=F("start_date")),
                name="app_booksession_dates_ordered",
            ),
        ]

    def __str__(self):
        """Return the book title and session info."""
        return f"{self.related_book.item.title} - Session {self.id}"

    def save(self, *args, **kwargs):
        """Save journey fields without recursively changing Book."""
        self.related_book._invalidate_progress_cache()
        super().save(*args, **kwargs)
        self.related_book._invalidate_progress_cache()

    @property
    def from_file(self):
        """Return whether a file wrote this read: it's its own, and joins no other."""
        return bool((self.pre_completion_progress or {}).get("from_file"))


class Comic(SeriesMedia):
    """Model for comics."""

    tracker = FieldTracker()
    current_attempt = models.ForeignKey(
        "ComicAttempt",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    undated_read_previous_attempt = models.ForeignKey(
        "ComicAttempt",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    read_override_previous_attempt = models.ForeignKey(
        "ComicAttempt",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )

    @tracker  # postpone field reset until after the save
    def save(self, *args, **kwargs):
        """Save without finishing anything by itself (MC-100)."""
        self._save_series(*args, **kwargs)


class SeriesAttempt(models.Model):
    """One read of a manga or comic: its status, dates and place (MC-000)."""

    class Origin(models.TextChoices):
        LIVE = "live", "Tracked attempt"
        DIRECT_LOG = "direct_log", "Direct log"
        IMPORTED = "imported", "Imported read"

    created_at = models.DateTimeField(auto_now_add=True)
    status = models.CharField(
        max_length=20,
        choices=Status,
        default=Status.IN_PROGRESS.value,
    )
    origin = models.CharField(max_length=20, choices=Origin, default=Origin.LIVE)
    start_date = models.DateField(null=True, blank=True)
    end_date = models.DateField(null=True, blank=True)
    # How many chapters or issues have been read in this attempt (MC-001, MC-002).
    place = models.PositiveIntegerField(default=0)
    progressed_on = models.DateField(null=True, blank=True)
    # Carries on from an earlier read, so its log isn't a reread (MC-200).
    continues = models.BooleanField(default=False)
    # The log screen has opened by itself for this attempt (MC-101), by this save, so a
    # retry after a lost answer still opens it.
    log_offered = models.BooleanField(default=False)
    log_offer_mutation_id = models.UUIDField(null=True, blank=True)
    completion_diary_entry = models.OneToOneField(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="%(class)s",
    )
    previous_tracked = models.BooleanField(default=False)
    # The number this attempt replaced, which an imported row can hold with no attempt.
    previous_place = models.PositiveIntegerField(default=0)
    previous_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    previous_attempt = models.ForeignKey(
        "self",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    previous_read_override = models.BooleanField(default=False)
    pre_completion_status = models.CharField(
        max_length=20,
        choices=Status,
        null=True,
        blank=True,
    )
    pre_completion = models.JSONField(null=True, blank=True)
    mutation_id = models.UUIDField(null=True, blank=True)
    completion_mutation_id = models.UUIDField(null=True, blank=True)

    class Meta:
        """Meta options for the model."""

        abstract = True
        ordering = ["tracking", "-created_at", "-id"]
        constraints = [
            UniqueConstraint(
                fields=["tracking"],
                condition=Q(status__in=[Status.IN_PROGRESS.value, Status.PAUSED.value]),
                name="%(app_label)s_%(class)s_one_open",
            ),
            UniqueConstraint(
                fields=["tracking", "mutation_id"],
                condition=Q(mutation_id__isnull=False),
                name="%(app_label)s_%(class)s_unique_mutation",
            ),
            UniqueConstraint(
                fields=["tracking", "completion_mutation_id"],
                condition=Q(completion_mutation_id__isnull=False),
                name="%(app_label)s_%(class)s_unique_log_mutation",
            ),
            CheckConstraint(
                condition=Q(start_date__isnull=True)
                | Q(end_date__isnull=True)
                | Q(end_date__gte=F("start_date")),
                name="%(app_label)s_%(class)s_dates_ordered",
            ),
        ]

    def __str__(self):
        """Return the title and attempt number."""
        return f"{self.tracking.item.title} - attempt {self.pk}"


class MangaAttempt(SeriesAttempt):
    """One read of a manga."""

    tracking = models.ForeignKey(Manga, on_delete=models.CASCADE, related_name="attempts")


class ComicAttempt(SeriesAttempt):
    """One read of a comic."""

    tracking = models.ForeignKey(Comic, on_delete=models.CASCADE, related_name="attempts")


class Music(Media):
    """Model for music releases."""

    direct_consumption = models.BooleanField(default=False)
    like_is_independent = models.BooleanField(default=False)
    rating_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    like_source = models.ForeignKey(
        "DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )

    tracker = FieldTracker()

    class Meta:
        ordering = ["user", "item", "-created_at"]
        constraints = [
            UniqueConstraint(
                fields=["user", "item"],
                name="app_music_unique_user_item",
            ),
        ]


class CustomPosterPreference(models.Model):
    """Model to store user's custom poster preferences for media items."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    item = models.ForeignKey(Item, on_delete=models.CASCADE)
    custom_image_url = models.URLField()
    # Tints the picker's own detail page; the Item's color follows the default poster.
    accent_color = models.CharField(max_length=8, blank=True, default="")
    # The cover of the edition its reader picked, not a pick of artwork: it goes with the
    # edition, a real pick replaces it, and it's never anyone else's default (BE-004).
    from_edition = models.BooleanField(default=False, db_default=False)
    # The pick an edition's cover stands in front of: back when the edition goes, and a
    # curator's is still everyone's default meanwhile.
    pick_behind_edition = models.URLField(blank=True, default="", db_default="")
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        """Meta options for the model."""
        constraints = [
            UniqueConstraint(
                fields=["user", "item"],
                name="unique_user_item_poster"
            )
        ]
        ordering = ["-updated_at"]

    def __str__(self):
        """Return string representation."""
        return f"{self.user.username}'s custom poster for {self.item.title}"


class BookEditionPreference(models.Model):
    """The copy of a book one reader holds: its edition, and its length if they typed one.

    docs/book-editions-contract.md. The Item stays everyone's, so nothing here changes it.
    """

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    item = models.ForeignKey(Item, on_delete=models.CASCADE)
    # Where the edition comes from and its id there; both blank with only a typed length.
    source = models.CharField(max_length=20, choices=Sources, blank=True, default="")
    edition_id = models.CharField(max_length=36, blank=True, default="")
    isbn_13 = models.CharField(max_length=13, blank=True, default="")
    isbn_10 = models.CharField(max_length=10, blank=True, default="")
    edition_format = models.CharField(max_length=100, blank=True, default="")
    publisher = models.CharField(max_length=255, blank=True, default="")
    # As the provider prints it: "1987-06-01", "1987" or Open Library's "June 1987".
    release_date = models.CharField(max_length=50, blank=True, default="")
    cover_url = models.URLField(max_length=500, blank=True, default="")
    edition_pages = models.PositiveIntegerField(null=True, blank=True)
    custom_pages = models.PositiveIntegerField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        """Meta options for the model."""

        constraints = [
            UniqueConstraint(
                fields=["user", "item"],
                name="unique_user_item_book_edition",
            ),
        ]
        ordering = ["-updated_at"]

    def __str__(self):
        """Return string representation."""
        return f"{self.user.username}'s edition of {self.item.title}"

    @property
    def total_pages(self):
        """The length typed wins over the edition's; None leaves the book's own."""
        return self.custom_pages or self.edition_pages

    @property
    def shown_cover(self):
        """The edition's cover, or "" when it has none a poster can hold."""
        limit = CustomPosterPreference._meta.get_field("custom_image_url").max_length
        return self.cover_url if len(self.cover_url) <= limit else ""


def edition_pages_by_title(user_ids, item_ids=None):
    """Return {(user id, item id): pages} for the copies with a length of their own."""
    rows = BookEditionPreference.objects.filter(user_id__in=user_ids)
    if item_ids is not None:
        rows = rows.filter(item_id__in=item_ids)
    return {
        (user_id, item_id): custom or edition
        for user_id, item_id, custom, edition in rows.values_list("user_id", "item_id", "custom_pages", "edition_pages")
        if custom or edition
    }


def prime_edition_pages(books):
    """Load many Books' own lengths in one query, for Book.total_pages."""
    books = list(books)
    if not books:
        return
    pages = edition_pages_by_title({book.user_id for book in books}, {book.item_id for book in books})
    for book in books:
        book._edition_pages = pages.get((book.user_id, book.item_id))


class PosterPalette(models.Model):
    """A poster's biggest colors by share of its pixels, keyed by the image they came from."""

    image_url = models.CharField(max_length=2000, unique=True)
    # [{"hex": "#0B0B0B", "share": 0.83}, ...], biggest share first.
    colors = models.JSONField(default=list)
    created_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        """Return string representation."""
        return self.image_url


class CustomBackdropPreference(models.Model):
    """Model to store user's custom backdrop preferences for media items."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    item = models.ForeignKey(Item, on_delete=models.CASCADE)
    custom_image_url = models.URLField()
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        """Meta options for the model."""
        constraints = [
            UniqueConstraint(
                fields=["user", "item"],
                name="unique_user_item_backdrop",
            )
        ]
        ordering = ["-updated_at"]

    def __str__(self):
        """Return string representation."""
        return f"{self.user.username}'s custom backdrop for {self.item.title}"


class CustomLogoPreference(models.Model):
    """Model to store user's custom title logo preferences for media items."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    item = models.ForeignKey(Item, on_delete=models.CASCADE)
    custom_image_url = models.URLField(max_length=500)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        """Meta options for the model."""

        constraints = [
            UniqueConstraint(
                fields=["user", "item"],
                name="unique_user_item_logo",
            )
        ]
        ordering = ["-updated_at"]

    def __str__(self):
        """Return string representation."""
        return f"{self.user.username}'s custom logo for {self.item.title}"


class DiaryEntry(models.Model):
    """Model to store diary entries for movie consumption."""

    history = HistoricalRecords(
        cascade_delete_history=True,
        excluded_fields=[
            "item",
            "user",
            "created_at",
        ],
    )

    created_at = models.DateTimeField(auto_now_add=True)
    item = models.ForeignKey(
        Item,
        on_delete=models.CASCADE,
        limit_choices_to={
            "media_type__in": [
                MediaTypes.MOVIE.value,
                MediaTypes.TV.value,
                MediaTypes.SEASON.value,
                MediaTypes.EPISODE.value,
                MediaTypes.ANIME.value,
                MediaTypes.MANGA.value,
                MediaTypes.BOOK.value,
                MediaTypes.GAME.value,
                MediaTypes.COMIC.value,
                MediaTypes.MUSIC.value,
            ]
        },
    )
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    consumed_at = models.DateTimeField()
    rating = models.DecimalField(
        null=True,
        blank=True,
        max_digits=3,
        decimal_places=1,
        validators=[
            DecimalValidator(3, 1),
            MinValueValidator(0),
            MaxValueValidator(10),
        ],
    )
    review = models.TextField(blank=True, default="")
    visibility = models.CharField(
        max_length=20,
        choices=[
            ("public", "Public"),
            ("followers", "Followers"),
            ("private", "Private"),
        ],
        default="public",
    )
    contains_spoilers = models.BooleanField(default=False)
    review_title = models.CharField(max_length=255, blank=True, default="")
    progress_snapshot = models.JSONField(null=True, blank=True)
    liked = models.BooleanField(default=False)
    is_rewatch = models.BooleanField(default=False)
    import_source = models.CharField(max_length=50, blank=True, default="")
    import_source_id = models.CharField(max_length=255, blank=True, default="")
    import_source_order = models.PositiveIntegerField(null=True, blank=True)
    # The log's favorite song (album logs) or episode (show and season logs), as
    # api.services.diary.favorite_payload describes it; null for none.
    favorite = models.JSONField(null=True, blank=True)
    tags = models.ManyToManyField('Tag', through='DiaryEntryTag', blank=True, related_name='diary_entries')
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        """Meta options for the model."""
        constraints = [
            UniqueConstraint(
                fields=["user", "import_source", "import_source_id"],
                condition=~Q(import_source="") & ~Q(import_source_id=""),
                name="app_diary_unique_import_source_record",
            ),
        ]
        indexes = [
            models.Index(fields=["user", "-consumed_at"]),
        ]
        ordering = ["-created_at"]

    def __str__(self):
        """Return string representation of the diary entry."""
        return f"{self.user.username}'s entry for {self.item} on {self.consumed_at}"

    def clean(self):
        """Validate that the item is a tracked media type."""
        if self.item.media_type not in [
            MediaTypes.MOVIE.value,
            MediaTypes.TV.value,
            MediaTypes.SEASON.value,
            MediaTypes.EPISODE.value,
            MediaTypes.ANIME.value,
            MediaTypes.MANGA.value,
            MediaTypes.BOOK.value,
            MediaTypes.GAME.value,
            MediaTypes.COMIC.value,
            MediaTypes.MUSIC.value,
        ]:
            raise ValidationError(
                "Diary entries can only be created for tracked media types."
            )
        super().clean()

    def save(self, *args, **kwargs):
        """Save the diary entry."""
        self.clean()
        super().save(*args, **kwargs)

    @property
    def rewatch_count(self):
        """Return number of times this movie has been logged before this entry."""
        return DiaryEntry.objects.filter(
            user=self.user,
            item=self.item,
            consumed_at__lt=self.consumed_at
        ).count()


class Tag(models.Model):
    """Model to store tags that can be attached to diary entries."""
    
    name = models.CharField(max_length=100, unique=True)
    created_at = models.DateTimeField(auto_now_add=True)
    usage_count = models.PositiveIntegerField(default=0)
    
    class Meta:
        """Meta options for the model."""
        ordering = ["-usage_count", "name"]
        indexes = [
            models.Index(fields=["name"]),
            models.Index(fields=["-usage_count"]),
        ]
    
    def __str__(self):
        """Return string representation of the tag."""
        return self.name
    
    def save(self, *args, **kwargs):
        """Save the tag with normalized name."""
        self.name = self.name.lower().strip()
        super().save(*args, **kwargs)
    
    def increment_usage(self):
        """Increment the usage count for this tag."""
        self.usage_count += 1
        self.save(update_fields=['usage_count'])
    
    def decrement_usage(self):
        """Decrement the usage count for this tag."""
        if self.usage_count > 0:
            self.usage_count -= 1
            self.save(update_fields=['usage_count'])


class DiaryEntryTag(models.Model):
    """Model to store the many-to-many relationship between diary entries and tags."""
    
    diary_entry = models.ForeignKey(DiaryEntry, on_delete=models.CASCADE, related_name='diary_entry_tags')
    tag = models.ForeignKey(Tag, on_delete=models.CASCADE, related_name='diary_entry_tags')
    created_at = models.DateTimeField(auto_now_add=True)
    
    class Meta:
        """Meta options for the model."""
        constraints = [
            UniqueConstraint(
                fields=["diary_entry", "tag"],
                name="unique_diary_entry_tag"
            )
        ]
        indexes = [
            models.Index(fields=["diary_entry"]),
            models.Index(fields=["tag"]),
        ]
        ordering = ["created_at"]
    
    def __str__(self):
        """Return string representation of the diary entry tag."""
        return f"{self.diary_entry} - {self.tag}"
    
    def save(self, *args, **kwargs):
        """Save the diary entry tag and update tag usage count."""
        is_new = self.pk is None
        super().save(*args, **kwargs)
        if is_new:
            self.tag.increment_usage()
    
    def delete(self, *args, **kwargs):
        """Delete the diary entry tag and update tag usage count."""
        tag = self.tag
        super().delete(*args, **kwargs)
        tag.decrement_usage()
