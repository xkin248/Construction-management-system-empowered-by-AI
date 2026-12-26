"""Request for Inspection — the fixed daily inspection to-do list.

A manager selects workers to carry out an inspection round; every selected
worker sees one ``inspection`` common task per day and closes it with a site
photo. The roster is fixed until changed and is saved as a full replacement.

Routes live under ``/inspections`` and stay separate from ``/common-tasks`` so the
three site-wide daily jobs keep their existing contract:

* ``GET    /inspections/foremen``            candidates for the checklist
* ``GET    /inspections/roster``             who is currently ticked
* ``PUT    /inspections/roster``             replace the roster (checklist save)
* ``DELETE /inspections/roster/{worker_id}`` untick one foreman
"""
from typing import Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.orm import Session

from app.database import get_db
from app.inspection_service import (
    list_roster,
    remove_from_roster,
    serialize_roster_row,
    set_roster,
    worker_skill_level,
)
from app.worker_pool import get_manager_workers
from app.routers.auth import project_for_user, require_any_authorized
from app.schemas import InspectionRosterRow, InspectionRosterSetIn
from app.trade_levels import FOREMAN

router = APIRouter(prefix="/inspections", tags=["🔍 Request for Inspection"])


def _project_id_param(project_id: Optional[int]) -> int:
    if not project_id:
        raise HTTPException(400, "project_id is required")
    try:
        return int(project_id)
    except (TypeError, ValueError):
        raise HTTPException(400, "project_id must be an integer")


def _foreman_rows(db: Session, manager_id: int) -> List[Dict[str, object]]:
    """Managed foremen who can be selected for inspection."""
    workers = sorted(get_manager_workers(db, manager_id), key=lambda w: w.name or "")
    rows: List[Dict[str, object]] = []
    for worker in workers:
        level = worker_skill_level(worker)
        if level != FOREMAN:
            continue
        rows.append(
            {
                "worker_id": worker.worker_id,
                "name": worker.name,
                "trade": worker.trade,
                "trade_level": level,
                "phone": worker.phone,
            }
        )
    return rows


@router.get("/foremen", response_model=List[Dict[str, object]])
def list_foremen(
    project_id: Optional[int] = Query(None),
    user=Depends(require_any_authorized),
    db: Session = Depends(get_db),
):
    """Managed foremen available for the project's inspection checklist."""
    pid = _project_id_param(project_id)
    project_for_user(db, user, pid, manager_only=True)
    return _foreman_rows(db, user.manager_id)


@router.get("/roster", response_model=List[InspectionRosterRow])
def get_roster(
    project_id: Optional[int] = Query(None),
    include_inactive: bool = Query(False),
    user=Depends(require_any_authorized),
    db: Session = Depends(get_db),
):
    """Who is on the fixed inspection roster for this project."""
    pid = _project_id_param(project_id)
    project_for_user(db, user, pid)
    return [
        serialize_roster_row(db, row)
        for row in list_roster(db, pid, include_inactive=include_inactive)
    ]


@router.put("/roster", response_model=List[InspectionRosterRow])
def replace_roster(
    payload: InspectionRosterSetIn,
    project_id: Optional[int] = Query(None),
    user=Depends(require_any_authorized),
    db: Session = Depends(get_db),
):
    """Full replacement of the roster (the UI is a checklist, not a diff).

    Unticked foremen are deactivated rather than deleted so yesterday's completed
    inspections stay readable. At most one managed foreman can be selected.
    Existing entries can be retained even after a skill-level change. Selected
    workers are added to this project if necessary.
    """
    pid = _project_id_param(project_id or payload.project_id)
    project_for_user(db, user, pid, manager_only=True)
    try:
        rows = set_roster(
            db, pid, payload.worker_ids, assigned_by=getattr(user, "id", None)
        )
    except ValueError as exc:
        raise HTTPException(422, str(exc))
    return [serialize_roster_row(db, row) for row in rows]


@router.delete("/roster/{worker_id}", response_model=Dict[str, object])
def remove_roster_member(
    worker_id: int,
    project_id: Optional[int] = Query(None),
    user=Depends(require_any_authorized),
    db: Session = Depends(get_db),
):
    """Untick a single foreman. Idempotent: removing an absent row is not an error."""
    pid = _project_id_param(project_id)
    project_for_user(db, user, pid, manager_only=True)
    removed = remove_from_roster(db, pid, worker_id)
    return {"project_id": pid, "worker_id": worker_id, "removed": removed}
