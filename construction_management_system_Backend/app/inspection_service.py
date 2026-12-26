"""Roster of foremen a manager ticks for the daily inspection to-do.

Product rules (2026-12):

* A manager may select managed workers whose skill level is foreman.
  Existing roster entries are kept until explicitly removed, even if their
  skill level has since changed.
* At most one foreman can be saved per project. Existing multi-person rosters
  remain intact until a manager explicitly replaces them.
* Setting the roster is a full replacement (the UI is a checklist of foremen),
  and removal only deactivates the row so history stays readable.

There is no ``workers.trade_level`` column in production — the level is derived
from ``workers.trade`` through :func:`app.trade_levels.trade_level`, which also
understands the legacy fine-grained trades still stored in old rows.
"""
from __future__ import annotations

from typing import Iterable, List, Optional, Sequence

from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.models import InspectionWorker, Project, Worker
from app.worker_pool import join_project, manager_worker_filter
from app.trade_levels import FOREMAN, trade_level

INSPECTION_KIND = "inspection"


def worker_skill_level(worker: Worker) -> Optional[str]:
    """Resolve the stored trade, including legacy camel-case spellings."""
    raw = worker.trade
    level = trade_level(raw)
    if level is None and raw:
        spaced = "".join(" " + ch if ch.isupper() else ch for ch in raw).strip()
        level = trade_level(spaced)
    return level


def list_roster(
    db: Session, project_id: int, include_inactive: bool = False
) -> List[InspectionWorker]:
    """Roster rows for a project, oldest first."""
    query = db.query(InspectionWorker).filter(
        InspectionWorker.project_id == int(project_id)
    )
    if not include_inactive:
        query = query.filter(InspectionWorker.is_active.is_(True))
    return query.order_by(InspectionWorker.id).all()


def active_foreman_ids(db: Session, project_id: int) -> List[int]:
    """Worker ids currently on the roster (order preserved)."""
    return [row.worker_id for row in list_roster(db, project_id)]


def _clean_ids(worker_ids: Iterable) -> List[int]:
    cleaned: List[int] = []
    for raw in worker_ids or []:
        try:
            wid = int(raw)
        except (TypeError, ValueError):
            raise ValueError("worker_ids must be integers")
        if wid not in cleaned:
            cleaned.append(wid)
    return cleaned


def set_roster(
    db: Session,
    project_id: int,
    worker_ids: Sequence[int],
    assigned_by: Optional[int] = None,
) -> List[InspectionWorker]:
    """Replace the roster with exactly *worker_ids*.

    Validation is all-or-nothing: unknown, unmanaged or newly selected
    non-foreman workers are rejected.
    Previously active workers missing from the new list are deactivated, not
    deleted. Selected workers join the project in the same transaction.
    """
    project_id = int(project_id)
    wanted = _clean_ids(worker_ids)
    if len(wanted) > 1:
        raise ValueError("only one foreman can be assigned per project")

    # Serialize roster replacements per project so simultaneous saves cannot
    # both insert different active foremen on databases that support row locks.
    project = db.query(Project).filter(Project.project_id == project_id).with_for_update().first()
    if project is None:
        raise ValueError("project does not exist")

    existing = {
        row.worker_id: row
        for row in db.query(InspectionWorker)
        .filter(InspectionWorker.project_id == project_id)
        .all()
    }

    if wanted:
        workers = db.query(Worker).filter(Worker.worker_id.in_(wanted)).order_by(Worker.worker_id).with_for_update().all()
        found = {w.worker_id: w for w in workers}
        missing = [wid for wid in wanted if wid not in found]
        if missing:
            raise ValueError(
                "unknown worker id(s): " + ", ".join(str(i) for i in missing)
            )
        if assigned_by is None:
            raise ValueError("manager identity is required")
        managed_ids = {row[0] for row in db.query(Worker.worker_id).filter(
            Worker.worker_id.in_(wanted), manager_worker_filter(assigned_by)
        ).all()}
        if any(wid not in managed_ids for wid in wanted):
            raise ValueError("one or more workers are not managed by you")
        if any(
            worker_skill_level(found[wid]) != FOREMAN
            and not (wid in existing and existing[wid].is_active)
            for wid in wanted
        ):
            raise ValueError("only foreman workers can be newly assigned to inspection")
        for wid in wanted:
            join_project(db, found[wid], project_id)
    wanted_set = set(wanted)

    for wid, row in existing.items():
        if wid not in wanted_set and row.is_active:
            row.is_active = False

    for wid in wanted:
        row = existing.get(wid)
        if row is None:
            db.add(
                InspectionWorker(
                    project_id=project_id,
                    worker_id=wid,
                    assigned_by=assigned_by,
                    is_active=True,
                )
            )
        else:
            row.is_active = True
            if assigned_by is not None:
                row.assigned_by = assigned_by

    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ValueError("Inspection roster changed; please refresh and try again") from exc
    return list_roster(db, project_id)


def remove_from_roster(db: Session, project_id: int, worker_id: int) -> bool:
    """Deactivate one roster row. Returns False when it was not on the roster."""
    row = (
        db.query(InspectionWorker)
        .filter(
            InspectionWorker.project_id == int(project_id),
            InspectionWorker.worker_id == int(worker_id),
        )
        .first()
    )
    if row is None or not row.is_active:
        return False
    row.is_active = False
    db.commit()
    return True


def serialize_roster_row(db: Session, row: InspectionWorker, worker: Optional[Worker] = None) -> dict:
    worker = worker or db.query(Worker).filter(Worker.worker_id == row.worker_id).first()
    return {
        "id": row.id,
        "project_id": row.project_id,
        "worker_id": row.worker_id,
        "worker_name": worker.name if worker else None,
        "worker_trade": worker.trade if worker else None,
        "trade_level": trade_level(worker.trade) if worker else None,
        "is_active": bool(row.is_active),
        "assigned_by": row.assigned_by,
        "created_at": (
            row.created_at.replace(tzinfo=None).isoformat() if row.created_at else None
        ),
    }
