"""ISBN cleaning, checking and conversion, shared by imports and book editions."""

import re

ISBN_RE = re.compile(r"[\s=\"'-]+")


def clean_isbn(value, *, length):
    """Return the ISBN of this length without its dashes, or "" when it isn't one."""
    cleaned = ISBN_RE.sub("", str(value or "")).upper()
    if length == 13 and valid_isbn13(cleaned):
        return cleaned
    if length == 10 and valid_isbn10(cleaned):
        return cleaned
    return ""


def isbn_pair(value):
    """Return (ISBN-13, ISBN-10) of either form, "" for one it doesn't have.

    A 979 ISBN has no ten-digit form. A 13-digit barcode that isn't a book's (978 or 979)
    is no ISBN.
    """
    isbn13 = clean_isbn(value, length=13)
    if isbn13 and not isbn13.startswith(("978", "979")):
        return "", ""
    isbn10 = clean_isbn(value, length=10)
    return isbn13 or isbn10_to_isbn13(isbn10), isbn10 or isbn13_to_isbn10(isbn13)


def valid_isbn13(value):
    if len(value) != 13 or not value.isdigit():
        return False
    total = sum((1 if index % 2 == 0 else 3) * int(digit) for index, digit in enumerate(value[:12]))
    return (10 - total % 10) % 10 == int(value[-1])


def valid_isbn10(value):
    if len(value) != 10 or not value[:9].isdigit() or not (value[-1].isdigit() or value[-1] == "X"):
        return False
    total = sum((10 - index) * (10 if digit == "X" else int(digit)) for index, digit in enumerate(value))
    return total % 11 == 0


def isbn10_to_isbn13(value):
    if not valid_isbn10(value):
        return ""
    prefix = f"978{value[:9]}"
    total = sum((1 if index % 2 == 0 else 3) * int(digit) for index, digit in enumerate(prefix))
    return f"{prefix}{(10 - total % 10) % 10}"


def isbn13_to_isbn10(value):
    if not valid_isbn13(value) or not value.startswith("978"):
        return ""
    body = value[3:12]
    total = sum((10 - index) * int(digit) for index, digit in enumerate(body))
    check = (11 - total % 11) % 11
    suffix = "X" if check == 10 else str(check)
    return f"{body}{suffix}"
