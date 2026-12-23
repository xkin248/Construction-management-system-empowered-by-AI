"""Background notification sweeper.

The notification *feed* (in-app rows + WebSocket/FCM push) is written by
``app.notification_service`` at the moment a business event happens, e.g. an
attendance alert.  One notification type has no such trigger because it is
*time* driven:

* ``task_overdue``     - a task's ``due_date`` has passed and it is not completed

(``daily_report`` used to be the second one; the daily report feature was
retired, so only the overdue-task sweep remains.)

This module owns that sweep.  A single daemon thread wakes up every
``NOTIFY_SWEEP_INTERVAL_SECONDS`` (default 30 min), scans once, and writes at
most one notification per subject per day, so the feed never floods.

Multi-worker behaviour: with several uvicorn workers every process starts its
own daemon thread, so the same task would be swept (and pushed) once per
process.  Two guards are stacked against that:

* an in-process non-blocking ``threading.Lock`` keeps a single process from
  running two sweeps at once, and
* every sweeper-driven notification carries a ``dedupe_key``
  (``task_overdue:<task_id>:<YYYY-MM-DD>``) that is backed by the unique index
  ``ix_notifications_dedupe_key``.  Only one process can commit that row; the
  others hit the constraint, roll back and stay silent, so a supervisor never
  receives the same alert from two workers.

The database constraint is the real cross-process guarantee; the lock is only a
cheap way to skip redundant work inside one process.

Environment switches:

* ``ENABLE_NOTIFY_SCHEDULER=0``  -> do not start the thread (tests, CI)
* ``NOTIFY_SWEEP_INTERVAL_SECONDS=<n>`` -> sweep period
* ``NOTIFY_SWEEP_INITIAL_DELAY_SECONDS=<n>`` -> wait before the first sweep
"""

from __future__ import annotations

import logging
import os
import threading
from datetime import date, datetime

logger = logging.getLogger("buildsmart.scheduler")

DEFAULT_INTERVAL_SECONDS = 1800
DEFAULT_INITIAL_DELAY_SECONDS = 120

# Statuses that mean "still owes work". Only "completed" is terminal in this app.
_OPEN_TASK_STATUSES = ("pending", "in_progress")

_stop_event = threading.Event()
_thread: threading.Thread | None = None

# Guards one sweep at a time *inside this process*. Every uvicorn worker has its
# own copy of this lock, so it cannot coordinate processes - the cross-process
# guarantee is the unique index on notifications.dedupe_key, which only lets one
# worker commit a given (task, day) notification.
_sweep_lock = threading.Lock()


def _env_int(name: str, default: int) -> int:
    raw = os.getenv(name)
    if not raw:
        return default
    try:
        return max(1, int(raw))
    except ValueError:
        return default


def _enabled() -> bool:
    return os.getenv("ENABLE_NOTIFY_SCHEDULER", "1").strip().lower() not in (
        "0", "false", "no", "off",
    )


def _utc_day_start() -> datetime:
    now = datetime.utcnow()
    return now.replace(hour=0, minute=0, second=0, microsecond=0)


def _already_notified(db, supervisor_id: int, ntype: str, entity: str, entity_id) -> bool:
    """True when a notification of this type for this subject was already
    written today (calendar-day check).

    This is only a cheap *fast skip*: it saves the insert attempt for subjects
    that are obviously done. It is racy by nature (two workers can both read
    "not notified" at the same instant), so the authoritative concurrency guard
    is the ``dedupe_key`` unique index applied when the row is inserted - see
    ``sweep_overdue_tasks``.
    """
    from app.models import Notification

    return (
        db.query(Notification)
        .filter(
            Notification.supervisor_id == supervisor_id,
            Notification.notification_type == ntype,
            Notification.related_entity_type == entity,
            Notification.related_entity_id == entity_id,
            Notification.created_at >= _utc_day_start(),
        )
        .count()
        > 0
    )


def overdue_dedupe_key(task_id, day: str | None = None) -> str:
    """Idempotency key for the overdue alert of one task on one UTC day."""
    if day is None:
        day = datetime.utcnow().strftime("%Y-%m-%d")
    return f"task_overdue:{task_id}:{day}"


def sweep_overdue_tasks(db) -> int:
    """Notify supervisors about tasks whose due date has passed.

    Returns the number of notifications actually written. Skipping early (lock
    busy, already notified, lost the unique-key race) is not an error: those
    sweeps legitimately send nothing.
    """
    # One sweep at a time per process. Non-blocking on purpose: if another sweep
    # is already running here, this one is pure duplication, so it returns
    # immediately. This does not span processes - see the module docstring.
    if not _sweep_lock.acquire(blocking=False):
        logger.debug("overdue sweep skipped: a sweep is already running in pid=%s", os.getpid())
        return 0
    try:
        return _sweep_overdue_tasks_locked(db)
    finally:
        _sweep_lock.release()


def _sweep_overdue_tasks_locked(db) -> int:
    """Body of one overdue sweep; called with ``_sweep_lock`` held."""
    from app.models import Project, Task
    from app.notification_service import notify_task_overdue

    today = date.today()
    day_key = datetime.utcnow().strftime("%Y-%m-%d")
    sent = 0
    overdue = (
        db.query(Task)
        .filter(
            Task.due_date.isnot(None),
            Task.due_date < today,
            Task.status.in_(_OPEN_TASK_STATUSES),
        )
        .all()
    )
    for task in overdue:
        project = db.query(Project).get(task.project_id)
        if not project or not project.supervisor_id:
            continue
        if _already_notified(db, project.supervisor_id, "task_overdue", "task", task.task_id):
            continue
        days_overdue = (today - task.due_date).days
        dedupe_key = overdue_dedupe_key(task.task_id, day_key)
        result = notify_task_overdue(
            db,
            project.supervisor_id,
            task.task_name,
            project.project_name,
            days_overdue=days_overdue,
            task_id=task.task_id,
            dedupe_key=dedupe_key,
        )
        if result is not None:
            sent += 1
            logger.info(
                "task_overdue notification sent: task=%s supervisor=%s (%s day(s)) pid=%s",
                task.task_id, project.supervisor_id, days_overdue, os.getpid(),
            )
        else:
            # Another worker committed this key first (or the supervisor muted
            # the type). Either way nothing was pushed, which is the point.
            logger.debug(
                "task_overdue notification not written (deduplicated or muted): "
                "task=%s key=%s pid=%s",
                task.task_id, dedupe_key, os.getpid(),
            )
    return sent


def run_sweep() -> dict:
    """Run one sweep. Imported lazily so the module stays cheap to import."""
    from app.database import SessionLocal

    # The pid makes it obvious in the logs when several worker processes are
    # sweeping at the same moment (only one can win a given dedupe_key).
    pid = os.getpid()
    stats = {"overdue": 0, "error": ""}
    db = SessionLocal()
    try:
        stats["overdue"] = sweep_overdue_tasks(db)
        if stats["overdue"]:
            logger.info("notification sweep done: overdue=%s pid=%s", stats["overdue"], pid)
        else:
            logger.debug("notification sweep done: nothing new pid=%s", pid)
        # Retention for rejected check-in selfies: deletes only the stored
        # photo objects, never the attendance rows. Lazy import keeps the
        # scheduler cheap to import and off the router's dependencies.
        try:
            from app.photo_retention import prune_rejected_attendance_photos

            prune_rejected_attendance_photos(db)
        except Exception as exc:  # retention must never break the sweep
            db.rollback()
            logger.warning(
                "photo retention sweep failed (pid=%s): %s", pid, type(exc).__name__
            )
    except Exception as exc:  # a bad sweep must never kill the thread
        db.rollback()
        stats["error"] = f"{type(exc).__name__}: {exc}".splitlines()[0]
        logger.error("notification sweep failed (pid=%s): %s", pid, stats["error"])
    finally:
        db.close()
    return stats


def _runner(initial_delay: int, interval: int) -> None:
    if _stop_event.wait(initial_delay):
        return
    while True:
        run_sweep()
        if _stop_event.wait(interval):
            return


def start_scheduler() -> bool:
    """Start the sweeper once. Returns True when the thread is running."""
    global _thread
    if not _enabled():
        logger.info("notification scheduler disabled by ENABLE_NOTIFY_SCHEDULER")
        return False
    if _thread and _thread.is_alive():
        return True
    initial = _env_int("NOTIFY_SWEEP_INITIAL_DELAY_SECONDS", DEFAULT_INITIAL_DELAY_SECONDS)
    interval = _env_int("NOTIFY_SWEEP_INTERVAL_SECONDS", DEFAULT_INTERVAL_SECONDS)
    _stop_event.clear()
    _thread = threading.Thread(
        target=_runner, args=(initial, interval), name="buildsmart-notify-sweeper", daemon=True
    )
    _thread.start()
    logger.info(
        "notification scheduler started (first sweep in %ss, then every %ss)", initial, interval
    )
    return True


def stop_scheduler() -> None:
    _stop_event.set()
