"""Retry deleted-project storage cleanup independently of notifications."""
import logging
import threading

logger = logging.getLogger(__name__)
_stop = threading.Event()
_thread = None


def _run():
    from app.database import SessionLocal
    from app.project_deletion import process_project_deletion_objects

    while not _stop.wait(30):
        db = SessionLocal()
        try:
            process_project_deletion_objects(db)
        except Exception as exc:
            db.rollback()
            logger.warning("Project cleanup sweep failed (%s)", type(exc).__name__)
        finally:
            db.close()


def start():
    global _thread
    if _thread and _thread.is_alive():
        return
    _stop.clear()
    _thread = threading.Thread(target=_run, name="project-cleanup", daemon=True)
    _thread.start()


def stop():
    _stop.set()
