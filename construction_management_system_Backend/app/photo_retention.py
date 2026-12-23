"""Retention policy for the selfies stored on rejected attendance attempts.

A rejected check-in keeps its selfie as evidence of the attempt (see
``app/routers/attendance.py``), but the object is only useful for a limited
review window.  Left alone, a worker who keeps trying from outside the fence
can fill the bucket with photos nobody will ever look at.

This module owns that lifecycle.  It is deliberately isolated from the router
so it can be called from the daily sweep, from a cron job or by hand without
importing FastAPI.
"""

from __future__ import annotations

import logging
from datetime import datetime, timedelta, timezone
from typing import Optional

from sqlalchemy import or_

from app import storage_service
from app.attendance_photo import ATTENDANCE_PHOTO_SUBDIR
from app.database import settings
from app.models import AttendanceLog

logger = logging.getLogger(__name__)

# Columns that may hold a stored object for one attendance row.
PHOTO_COLUMNS = ("in_photo_path", "out_photo_path")

REJECTED_STATUS = "rejected"


def _is_sqlite(db) -> bool:
    """Whether the session is bound to SQLite (no timezone-aware datetimes)."""
    try:
        bind = db.get_bind()
        name = bind.dialect.name
    except Exception:  # pragma: no cover - defensive, dialects vary
        return True
    return name == "sqlite"


def _reference_time(db, now: Optional[datetime]) -> datetime:
    """The instant the retention window is measured from."""
    reference = now or datetime.utcnow()
    if reference.tzinfo is not None:
        reference = reference.astimezone(timezone.utc)
        # SQLite stores naive strings, so an offset would break comparisons.
        if _is_sqlite(db):
            reference = reference.replace(tzinfo=None)
    return reference


def _resolve_retention_days(retention_days: Optional[int]) -> int:
    """Effective retention window in days (``<= 0`` disables pruning)."""
    if retention_days is not None:
        try:
            return int(retention_days)
        except (TypeError, ValueError):
            logger.warning(
                "photo retention: ignoring invalid retention_days=%r", retention_days
            )
    try:
        return int(settings.REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS)
    except (TypeError, ValueError):  # pragma: no cover - config typo
        logger.warning(
            "photo retention: invalid REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS, "
            "falling back to 7 days"
        )
        return 7


def _delete_photo(key: str) -> bool:
    """Delete one stored object; True when it is gone afterwards.

    Goes through :func:`app.storage_service.delete_object`, the single public
    entry point that removes the object from local disk *and* from the Supabase
    bucket, so this module never touches a bucket or a path directly.
    """
    try:
        if storage_service.delete_object(key):
            return True
        # delete_object() is best effort and also reports False when there was
        # nothing to remove (an operator wiped uploads/, or a previous run died
        # between deleting the object and committing).  Probe once before
        # counting it as a failure, otherwise such a row stays dirty forever.
        if storage_service.local_exists(key, root_subdir=ATTENDANCE_PHOTO_SUBDIR):
            return False
        if storage_service.remote_enabled() and storage_service.remote_exists(key):
            return False
        logger.info("photo retention: %s was already absent", key)
        return True
    except Exception as exc:  # a storage hiccup must not abort the sweep
        logger.warning("photo retention: could not delete %s (%s: %s)", key, type(exc).__name__, exc)
        return False


def prune_rejected_attendance_photos(
    db,
    retention_days: Optional[int] = None,
    now: Optional[datetime] = None,
) -> dict:
    """Delete the selfies of rejected attendance rows older than N days.

    Policy:
      * The window comes from ``settings.REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS``
        (default 7 days) and can be overridden per call with ``retention_days``;
        a value of zero or less disables pruning.
      * Only rows with ``status == "rejected"`` whose ``check_in_time`` is older
        than ``now - retention_days`` are touched.  ``now`` defaults to
        ``datetime.utcnow()`` and exists so tests can move the clock.
      * Only the stored photo objects are deleted.  The ``AttendanceLog`` row
        itself is never deleted: the row is the record of the attempt, the
        photo is the part that can be dropped.
      * ``in_photo_path`` and ``out_photo_path`` are cleared independently.  A
        column is set to ``None`` and committed only after its object was
        actually removed; a storage error is logged as a warning, the column is
        left untouched and the remaining rows are still processed.
      * Idempotent: a row whose photo columns are already ``None`` is not
        selected again, so running the function twice is safe.

    Returns ``{"scanned": n, "cleared": n, "failed": n}`` where ``scanned`` is
    the number of rejected rows that still held at least one photo, and
    ``cleared`` / ``failed`` count individual photo objects (a row can hold an
    in-photo and an out-photo).
    """
    stats = {"scanned": 0, "cleared": 0, "failed": 0}

    days = _resolve_retention_days(retention_days)
    if days <= 0:
        logger.info("photo retention: disabled (retention_days=%s)", days)
        return stats

    reference = _reference_time(db, now)
    cutoff = reference - timedelta(days=days)

    try:
        rows = (
            db.query(AttendanceLog)
            .filter(
                AttendanceLog.status == REJECTED_STATUS,
                AttendanceLog.check_in_time.isnot(None),
                AttendanceLog.check_in_time < cutoff,
                or_(
                    AttendanceLog.in_photo_path.isnot(None),
                    AttendanceLog.out_photo_path.isnot(None),
                ),
            )
            .order_by(AttendanceLog.attendance_id)
            .all()
        )
    except Exception as exc:
        logger.error(
            "photo retention: could not query rejected attendance (%s: %s)",
            type(exc).__name__,
            exc,
        )
        db.rollback()
        return stats

    for row in rows:
        stats["scanned"] += 1
        changed = False
        for column in PHOTO_COLUMNS:
            key = getattr(row, column, None)
            if not key:
                continue
            if _delete_photo(key):
                setattr(row, column, None)
                changed = True
                stats["cleared"] += 1
            else:
                stats["failed"] += 1

        if changed:
            try:
                db.commit()
            except Exception as exc:
                # Keep going: the objects are gone, so the next run will simply
                # retry clearing the columns.
                db.rollback()
                logger.error(
                    "photo retention: commit failed for attendance_id=%s (%s: %s)",
                    getattr(row, "attendance_id", "?"),
                    type(exc).__name__,
                    exc,
                )

    if stats["scanned"]:
        logger.info(
            "photo retention done: scanned=%s cleared=%s failed=%s retention_days=%s",
            stats["scanned"],
            stats["cleared"],
            stats["failed"],
            days,
        )
    return stats
