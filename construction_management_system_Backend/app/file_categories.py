"""The four file drawers the app exposes, plus the legacy-value bridge.

Product decision (2026-12): the Files tab is exactly four folders —
``daily_site_photo``, ``drawings``, ``delivery_order``, ``request_for_inspection``.
The old free-form values (``attachment`` / ``photos`` / ``documents``) are gone
from the API surface, but rows written before the change still carry them, so
:func:`normalise` maps them instead of rejecting, and
:func:`infer_category` only guesses when the client sends nothing usable.

The mapping used by the one-off data migration lives here as
:data:`LEGACY_MAP` so the migration script and the runtime stay in sync.
"""
from __future__ import annotations

from typing import Optional

DAILY_SITE_PHOTO = "daily_site_photo"
DRAWINGS = "drawings"
DELIVERY_ORDER = "delivery_order"
REQUEST_FOR_INSPECTION = "request_for_inspection"

FILE_CATEGORIES = (
    DAILY_SITE_PHOTO,
    DRAWINGS,
    DELIVERY_ORDER,
    REQUEST_FOR_INSPECTION,
)
DEFAULT_CATEGORY = DAILY_SITE_PHOTO

# Old value -> new value. ``photos`` was site-progress imagery, which is exactly
# what Daily Site Photo holds; ``attachment`` was the old catch-all default.
LEGACY_MAP = {
    "photos": DAILY_SITE_PHOTO,
    "photo": DAILY_SITE_PHOTO,
    "attachment": DAILY_SITE_PHOTO,
    "documents": DRAWINGS,
    "document": DRAWINGS,
    "drawing": DRAWINGS,
    "plans": DRAWINGS,
    "delivery": DELIVERY_ORDER,
    "delivery order": DELIVERY_ORDER,
    "do": DELIVERY_ORDER,
    "inspection": REQUEST_FOR_INSPECTION,
    "request for inspection": REQUEST_FOR_INSPECTION,
    "daily site photo": DAILY_SITE_PHOTO,
    "daily_site_photos": DAILY_SITE_PHOTO,
}

# Name hints used only when the client sends no category at all.
_NAME_HINTS = (
    (DRAWINGS, ("drawing", "plan", "blueprint", "layout", "elevation", "section")),
    (DELIVERY_ORDER, ("delivery", "d/o", "do-", "do_", "invoice", "consignment", "lorry")),
    (REQUEST_FOR_INSPECTION, ("inspection", "inspect", "rfi", "checklist")),
)


def normalise(value: Optional[str]) -> Optional[str]:
    """Return a canonical category, or ``None`` when the input is empty.

    Accepts the four current values, case/spacing variants of them, and the
    legacy values so an old client keeps working. Unknown values raise so a typo
    cannot silently create a fifth folder.
    """
    text = " ".join(str(value or "").strip().lower().replace("-", "_").split())
    if not text:
        return None
    text = text.replace(" ", "_")
    if text in FILE_CATEGORIES:
        return text
    legacy = LEGACY_MAP.get(text.replace("_", " "))
    if legacy:
        return legacy
    raise ValueError(
        "file_category must be one of: " + ", ".join(FILE_CATEGORIES)
    )


def infer_category(filename: Optional[str], mime_type: Optional[str]) -> str:
    """Best-effort category for an upload that named none.

    Images are site photos; anything else is guessed from the file name, and
    falls back to Drawings (the drawer that accepts every document type).
    """
    if mime_type and mime_type.startswith("image/"):
        return DAILY_SITE_PHOTO
    name = str(filename or "").lower()
    for category, hints in _NAME_HINTS:
        if any(hint in name for hint in hints):
            return category
    return DRAWINGS
