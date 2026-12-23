import logging
import os
import uuid
from datetime import datetime
from typing import Optional, Tuple
from PIL import Image
from fastapi import UploadFile, HTTPException

logger = logging.getLogger(__name__)

# Configuration
UPLOAD_DIR = "uploads"
THUMBNAIL_DIR = "thumbnails"
MAX_FILE_SIZE = 50 * 1024 * 1024
# Uploads are streamed to disk in chunks: a 50MB document must never be held in
# worker memory at once, and the byte count is accumulated from what actually
# arrived instead of trusting the client's ``file.size``.
CHUNK_SIZE = 1024 * 1024
# How many leading bytes the magic-byte check needs. The longest signature we
# look for is the 8-byte PNG header (plus 4 extra bytes to look inside a RIFF
# container), so 32 bytes is plenty and keeps the read cheap.
SNIFF_BYTES = 32

ALLOWED_MIME_TYPES = {
    "image/jpeg", "image/png", "image/gif", "image/webp",
    "application/pdf",
    "application/msword", "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "application/vnd.ms-excel", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    "application/vnd.ms-powerpoint", "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    "text/plain",
    # CAD files are part of the Drawings drawer; browsers send either the
    # registered type or a generic one for .dwg.
    "image/vnd.dwg", "application/acad", "application/x-dwg",
}
IMAGE_MIME_TYPES = {"image/jpeg", "image/png", "image/gif", "image/webp"}
THUMBNAIL_SIZE = (200, 200)

# --------------------------------------------------------------------------- #
# Content sniffing
#
# ``UploadFile.content_type`` is supplied by the client, so on its own it proves
# nothing: an HTML or an executable labelled ``application/pdf`` would sail past
# a MIME-only check. Every upload is therefore classified from its magic bytes
# and the declared type only has to agree with what the bytes really are.
#
# Families group the formats a client may legitimately confuse: both OOXML
# (zip container) and the legacy OLE formats are "office", so a renamed
# .doc <-> .docx is corrected instead of rejected.
# --------------------------------------------------------------------------- #
_FAMILY_ZIP = "zip"
_FAMILY_OLE = "ole"
_OFFICE_FAMILIES = frozenset({_FAMILY_ZIP, _FAMILY_OLE})

# Magic bytes per family, checked in order. ``webp`` and DWG need a second
# look, handled in ``sniff_family``.
_MAGIC_PREFIXES = (
    ("pdf", (b"%PDF-",)),
    ("png", (b"\x89PNG\r\n\x1a\n",)),
    ("jpeg", (b"\xff\xd8\xff",)),
    ("gif", (b"GIF87a", b"GIF89a")),
    ("ole", (b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1",)),
    ("zip", (b"PK\x03\x04", b"PK\x05\x06", b"PK\x07\x08")),
    ("dwg", (b"AC10",)),
)

# Extension -> format family, and the canonical MIME type for that extension.
_EXTENSION_FAMILIES = {
    "pdf": "pdf",
    "jpg": "jpeg", "jpeg": "jpeg",
    "png": "png",
    "gif": "gif",
    "webp": "webp",
    "docx": _FAMILY_ZIP, "xlsx": _FAMILY_ZIP, "pptx": _FAMILY_ZIP,
    "doc": _FAMILY_OLE, "xls": _FAMILY_OLE, "ppt": _FAMILY_OLE,
    "dwg": "dwg",
}
_EXTENSION_MIME_TYPES = {
    "pdf": "application/pdf",
    "jpg": "image/jpeg", "jpeg": "image/jpeg",
    "png": "image/png",
    "gif": "image/gif",
    "webp": "image/webp",
    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    "doc": "application/msword",
    "xls": "application/vnd.ms-excel",
    "ppt": "application/vnd.ms-powerpoint",
    "dwg": "image/vnd.dwg",
}
_MIME_TO_FAMILY = {mime: _EXTENSION_FAMILIES[ext] for ext, mime in _EXTENSION_MIME_TYPES.items()}
# Extensions that name a specific Office document inside a ZIP/OLE container.
_OFFICE_EXTENSIONS = frozenset({"docx", "xlsx", "pptx", "doc", "xls", "ppt"})
_FAMILY_DEFAULT_MIME = {
    "pdf": "application/pdf",
    "jpeg": "image/jpeg",
    "png": "image/png",
    "gif": "image/gif",
    "webp": "image/webp",
    "dwg": "image/vnd.dwg",
    _FAMILY_ZIP: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    _FAMILY_OLE: "application/msword",
}
# A text checklist carries no magic bytes, so it is the one family accepted on
# the strength of its extension — and only with a text MIME type.
_PLAIN_TEXT_EXTENSIONS = {"txt", "csv", "md"}
_PLAIN_TEXT_MIME_TYPES = {"text/plain", "text/csv", "text/markdown"}

_ALLOWED_DESCRIPTION = "PDF, DOCX, XLSX, PPTX, DOC, XLS, PPT, DWG, JPEG, PNG, GIF, WEBP, TXT"


def _too_large_message() -> str:
    return f"File size exceeds maximum limit of {MAX_FILE_SIZE // (1024 * 1024)}MB"


def sniff_family(head: bytes) -> Optional[str]:
    """Return the format family the leading bytes actually belong to."""
    if not head:
        return None
    for family, prefixes in _MAGIC_PREFIXES:
        if any(head.startswith(prefix) for prefix in prefixes):
            return family
    # RIFF is a container; only the WEBP form is a picture we accept.
    if head.startswith(b"RIFF") and head[8:12] == b"WEBP":
        return "webp"
    return None


def _families_compatible(left: Optional[str], right: Optional[str]) -> bool:
    if not left or not right:
        return False
    if left == right:
        return True
    return left in _OFFICE_FAMILIES and right in _OFFICE_FAMILIES


def resolve_content_type(declared: str, head: bytes, filename: str) -> str:
    """Decide the stored MIME type from the bytes, not from the client's claim.

    ``declared`` is the client's ``content_type`` (lower-cased, parameters
    stripped). Raises :class:`HTTPException` (400) when the bytes cannot be
    identified, when the declared type contradicts them, or when the resulting
    type is outside the business allow-list.
    """
    sniffed = sniff_family(head)
    ext = os.path.splitext(filename or "")[1].lower().lstrip(".")
    ext_family = _EXTENSION_FAMILIES.get(ext)
    declared_family = _MIME_TO_FAMILY.get(declared)

    if sniffed is None:
        if ext in _PLAIN_TEXT_EXTENSIONS and declared in _PLAIN_TEXT_MIME_TYPES:
            return "text/plain"
        raise HTTPException(
            status_code=400,
            detail=(
                "Cannot verify the file type from its content: the leading bytes "
                f"{head[:8]!r} match no supported format "
                f"(declared {declared or 'no content type'}). Allowed types: "
                f"{_ALLOWED_DESCRIPTION}."
            ),
        )

    # A declared type that disagrees with reality is the classic disguise
    # (an .html or .exe sent as application/pdf), so it is a hard reject.
    if declared_family and not _families_compatible(declared_family, sniffed):
        raise HTTPException(
            status_code=400,
            detail=(
                f"Declared content type {declared} does not match the uploaded "
                f"content: the leading bytes {head[:8]!r} identify it as "
                f"{sniffed.upper()} content. Allowed types: {_ALLOWED_DESCRIPTION}."
            ),
        )

    # ZIP and OLE are generic containers: at byte level any archive looks like a
    # docx. Only an Office document may be stored from one, so either the
    # extension or the declared type has to name a specific Office format —
    # otherwise an ordinary .zip would be filed away as a Word document.
    if sniffed in _OFFICE_FAMILIES and ext not in _OFFICE_EXTENSIONS and declared_family is None:
        raise HTTPException(
            status_code=400,
            detail=(
                "The uploaded file is a ZIP/OLE container, but neither its name "
                f"({filename!r}) nor its declared type ({declared or 'none'}) "
                "identifies an Office document. Office files must use a "
                "docx/xlsx/pptx/doc/xls/ppt extension. Allowed types: "
                f"{_ALLOWED_DESCRIPTION}."
            ),
        )

    # Prefer the extension when it is consistent with the bytes, then the
    # declared type, and only then the family default. This keeps a renamed
    # office file (or a generic octet-stream) on a sensible stored MIME type.
    if ext_family and _families_compatible(ext_family, sniffed):
        chosen = _EXTENSION_MIME_TYPES[ext]
    elif declared_family and _families_compatible(declared_family, sniffed):
        chosen = declared
    else:
        chosen = _FAMILY_DEFAULT_MIME[sniffed]

    if sniffed != ext_family and ext:
        logger.info(
            "Upload %r: extension .%s does not match sniffed %s content; storing as %s",
            filename, ext, sniffed, chosen,
        )

    if chosen not in ALLOWED_MIME_TYPES:
        raise HTTPException(
            status_code=400,
            detail=(
                f"File type {chosen} (detected from content) is not allowed. "
                f"Allowed types: {_ALLOWED_DESCRIPTION}."
            ),
        )
    return chosen


def _remove_quietly(path: str) -> None:
    """Best-effort removal of a partial upload."""
    try:
        if path and os.path.exists(path):
            os.remove(path)
    except OSError as exc:  # pragma: no cover - disk-level oddity
        logger.warning("Could not remove temporary upload %s: %s", path, exc)


def ensure_upload_dirs():
    os.makedirs(UPLOAD_DIR, exist_ok=True)
    os.makedirs(THUMBNAIL_DIR, exist_ok=True)


def get_date_path() -> str:
    now = datetime.now()
    return os.path.join(str(now.year), f"{now.month:02d}", f"{now.day:02d}")


def generate_unique_filename(original_name: str) -> Tuple[str, str]:
    ext = os.path.splitext(original_name)[1]
    unique_name = f"{uuid.uuid4().hex}{ext}"
    return unique_name, ext


async def save_upload_file(file: UploadFile) -> Tuple[str, str, int, str]:
    """Stream an upload to disk and return (path, stored_name, size, mime_type).

    The body is copied in ``CHUNK_SIZE`` blocks to a ``.part`` file, so a large
    document never sits in memory. The size returned is the number of bytes
    actually written, which also covers chunked uploads that carry no
    ``Content-Length`` (``file.size is None``) — those are measured instead of
    being rejected.
    """
    ensure_upload_dirs()

    original_name = file.filename or "unknown"
    declared_type = (file.content_type or "").split(";")[0].strip().lower()

    # Fast path only: a client that honestly declares an oversized payload is
    # rejected before anything is written. The declared value is not trusted —
    # the actual byte count below is re-checked against the same limit.
    if file.size is not None and file.size > MAX_FILE_SIZE:
        raise HTTPException(status_code=400, detail=_too_large_message())

    date_path = get_date_path()
    full_upload_dir = os.path.join(UPLOAD_DIR, date_path)
    os.makedirs(full_upload_dir, exist_ok=True)

    stored_name, ext = generate_unique_filename(original_name)
    file_path = os.path.join(full_upload_dir, stored_name)
    part_path = f"{file_path}.part"

    total = 0
    head = b""
    content_type: Optional[str] = None

    try:
        with open(part_path, "wb") as sink:
            while True:
                chunk = await file.read(CHUNK_SIZE)
                if not chunk:
                    break
                if not head:
                    # Classify before a single byte reaches its final name, so a
                    # disguised file never looks like a stored document.
                    head = chunk[:SNIFF_BYTES]
                    content_type = resolve_content_type(declared_type, head, original_name)
                total += len(chunk)
                if total > MAX_FILE_SIZE:
                    raise HTTPException(status_code=400, detail=_too_large_message())
                sink.write(chunk)
    except BaseException:
        # Covers the HTTPExceptions above and client disconnects alike.
        _remove_quietly(part_path)
        raise

    if total == 0:
        _remove_quietly(part_path)
        raise HTTPException(status_code=400, detail="Uploaded file is empty")

    os.replace(part_path, file_path)
    return file_path, stored_name, total, content_type or declared_type or "application/octet-stream"


def create_thumbnail(file_path: str, stored_name: str, mime_type: str) -> Optional[str]:
    if mime_type not in IMAGE_MIME_TYPES:
        return None

    try:
        ensure_upload_dirs()
        date_path = get_date_path()
        full_thumb_dir = os.path.join(THUMBNAIL_DIR, date_path)
        os.makedirs(full_thumb_dir, exist_ok=True)

        name_without_ext = os.path.splitext(stored_name)[0]
        thumb_name = f"{name_without_ext}_thumb.jpg"
        thumb_path = os.path.join(full_thumb_dir, thumb_name)

        with Image.open(file_path) as img:
            img.thumbnail(THUMBNAIL_SIZE)
            if img.mode in ("RGBA", "P"):
                img = img.convert("RGB")
            img.save(thumb_path, "JPEG", quality=85)

        return thumb_path
    except Exception as exc:
        # A missing thumbnail degrades the preview, it must not fail the upload.
        # Logged so "the grid shows no preview" has a cause in the server log.
        logger.warning("Thumbnail generation failed for %s: %s", stored_name, exc)
        return None


def delete_file(file_path: str, thumbnail_path: Optional[str] = None):
    if file_path and os.path.exists(file_path):
        os.remove(file_path)
    if thumbnail_path and os.path.exists(thumbnail_path):
        os.remove(thumbnail_path)
