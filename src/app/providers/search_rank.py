import math
import unicodedata

from django.conf import settings

from app.models import MediaTypes

RANKING_KEYS = {
    "artist_name",
    "author_name",
    "edition_count",
    "first_publish_year",
    "first_release_date",
    "game_type",
    "num_scoring_users",
    "original_title",
    "popularity",
    "provider_rank_boost",
    "rating",
    "ratings_average",
    "ratings_count",
    "total_rating",
    "total_rating_count",
    "total_listen_count",
    "total_user_count",
    "vote_count",
}
# The least relevance of a title with the query for its name, little words aside.
SAME_NAME = 96
STOP_WORDS = {
    "a",
    "an",
    "and",
    "de",
    "der",
    "el",
    "la",
    "le",
    "of",
    "the",
}


def normalize_search_text(value):
    """Normalize search text for forgiving ranking comparisons."""
    chars = []
    for char in unicodedata.normalize("NFKD", str(value or "")):
        if unicodedata.combining(char):
            continue
        category = unicodedata.category(char)
        chars.append(char.casefold() if category[0] in {"L", "N"} else " ")
    return " ".join("".join(chars).split())


def rank_results(query, results, media_type=None, *, preserve_ranking_fields=False):
    """Return results ordered by relevance, popularity, and metadata quality."""
    ranked = [
        (_score(query, result, media_type), -index, result)
        for index, result in enumerate(results)
    ]
    ranked.sort(reverse=True)
    if preserve_ranking_fields:
        return [result for _, _, result in ranked]
    return [_without_ranking_fields(result) for _, _, result in ranked]


def rank_mixed_results(query, candidates, *, limit):
    """Rank provider-ranked candidates together with the shared search score."""
    ranked = sorted(
        candidates,
        key=lambda candidate: (
            -_score(query, candidate[1], candidate[1].get("media_type")),
            candidate[0],
            str(candidate[1].get("media_type") or ""),
            str(candidate[1].get("source") or ""),
            str(candidate[1].get("media_id") or candidate[1].get("id") or ""),
        ),
    )
    return [_without_ranking_fields(result) for _, result in ranked[:limit]]


def _score(query, result, media_type):
    normalized_query = normalize_search_text(query)
    normalized_title = normalize_search_text(result.get("title") or result.get("name"))
    score = max(
        _title_relevance(normalized_query, normalized_title),
        _original_relevance(normalized_query, result),
        _artist_relevance(normalized_query, normalized_title, result),
    )
    popularity = _popularity_score(result)
    score += popularity
    score += _metadata_score(result)
    score += _media_type_score(result, media_type)
    score += _first_number(result, ("provider_rank_boost",))
    score -= _junk_penalty(normalized_query, normalized_title, result, popularity)
    return score


def _title_relevance(normalized_query, normalized_title):
    query_tokens = normalized_query.split()
    title_tokens = normalized_title.split()
    return _relevance_score(
        normalized_query,
        normalized_title,
        query_tokens,
        title_tokens,
        _without_stop_words(query_tokens),
        _without_stop_words(title_tokens),
    )


def _original_relevance(normalized_query, result):
    """Score a title by its original name, when that is what was searched for.

    "Death Weekend" is The House by the Lake, and "Cidade de Deus" is City of God. A
    name that is only like the query says nothing of a title shown under another.
    """
    relevance = _title_relevance(normalized_query, normalize_search_text(result.get("original_title")))
    return relevance if relevance >= SAME_NAME else 0


def _artist_relevance(normalized_query, normalized_title, result):
    """Score the title against the query words that aren't in the artist's name.

    "renaissance beyonce" then matches Beyoncé's "RENAISSANCE" exactly. A query
    found entirely in the artist's name scores as every word found. Little words
    stay with the title, so "the wall" doesn't match "Wall" by The Kills exactly.
    """
    artist_tokens = set(normalize_search_text(result.get("artist_name")).split()) - STOP_WORDS
    query_tokens = normalized_query.split()
    title_words = [token for token in query_tokens if token not in artist_tokens]
    if len(title_words) == len(query_tokens):
        return 0
    if not title_words:
        return 42  # every word found, as in _relevance_score
    return _title_relevance(" ".join(title_words), normalized_title)


def _relevance_score(
    normalized_query,
    normalized_title,
    query_tokens,
    title_tokens,
    canonical_query,
    canonical_title,
):
    if not normalized_query or not normalized_title:
        return 0
    if normalized_title == normalized_query:
        return 100
    if canonical_query and canonical_title == canonical_query:
        return SAME_NAME
    if normalized_title.startswith(f"{normalized_query} "):
        return 76
    if canonical_query and canonical_title.startswith(f"{canonical_query} "):
        return 74
    if f" {normalized_query} " in f" {normalized_title} ":
        return 66
    if _tokens_in_order(query_tokens, title_tokens):
        return 52
    if query_tokens and all(token in title_tokens for token in query_tokens):
        return 42
    return sum(8 for token in query_tokens if token in title_tokens)


def _tokens_in_order(query_tokens, title_tokens):
    if not query_tokens:
        return False
    pos = 0
    for token in title_tokens:
        if token == query_tokens[pos]:
            pos += 1
            if pos == len(query_tokens):
                return True
    return False


def _without_stop_words(tokens):
    return " ".join(token for token in tokens if token not in STOP_WORDS)


def _popularity_score(result):
    count = _first_number(
        result,
        (
            "total_rating_count",
            "total_user_count",
            "ratings_count",
            "score_count",
            "num_scoring_users",
            "vote_count",
            "edition_count",
        ),
    )
    popularity = _first_number(result, ("total_listen_count", "popularity"))
    count_score = min(45, math.log10(count + 1) * 11) if count else 0
    popularity_score = min(25, math.log10(popularity + 1) * 8) if popularity else 0
    return count_score + popularity_score


def _metadata_score(result):
    score = 0
    if _has_real_image(result):
        score += 10
    if result.get("release_date") or result.get("first_release_date") or result.get("first_publish_year"):
        score += 6
    if result.get("author_name"):
        score += 4
    if _first_number(result, ("rating", "ratings_average", "total_rating")):
        score += 3
    return score


def _media_type_score(result, media_type):
    if media_type != MediaTypes.GAME.value:
        return 0
    game_type = result.get("game_type")
    if game_type in {0, 8, 9, 10}:
        return 10
    if game_type == 4:
        return 3
    if game_type in {1, 2, 3, 5, 6, 7}:
        return -12
    return 0


def _junk_penalty(normalized_query, normalized_title, result, popularity):
    if normalized_title != normalized_query:
        return 0
    if not normalized_query or len(normalized_query.split()) > 3:
        return 0
    has_quality = (
        _has_real_image(result)
        or result.get("release_date")
        or result.get("first_publish_year")
        or result.get("author_name")
        or popularity
    )
    return 60 if not has_quality else 0


def _first_number(result, keys):
    for key in keys:
        value = result.get(key)
        if value is None:
            continue
        try:
            return float(value)
        except (TypeError, ValueError):
            continue
    return 0


def _has_real_image(result):
    image = result.get("image") or result.get("poster_path") or result.get("cover_i")
    return bool(image and image != settings.IMG_NONE)


def _without_ranking_fields(result):
    return {key: value for key, value in result.items() if key not in RANKING_KEYS}
