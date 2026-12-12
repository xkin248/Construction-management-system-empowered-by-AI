"""Request for Inspection — the fixed daily inspection to-do list.

A supervisor ticks the foremen who must carry out an inspection round; from then
on every ticked foreman sees one ``inspection`` common task per day and closes it
with a site photo.  Only ``trade_level == foreman`` workers can be ticked, and the
roster is *fixed* (no per-day reselection), which is why setting it is a single
full-replacement call.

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
)
from app.models import Worker
from app.routers.auth import project_for_user, require_any_authorized
from app.schemas import InspectionRosterRow, InspectionRosterSetIn
from app.trade_levels import FOREMAN, trade_level

router = APIRouter(prefix="/inspections", tags=["🔍 Request for Inspection"])


def _project_id_param(project_id: Optional[int]) -> int:
    if not project_id:
        raise HTTPException(400, "project_id is required")
    try:
        return int(project_id)
    except (TypeError, ValueError):
        raise HTTPException(400, "project_id must be an integer")


def _foreman_rows(db: Session, project_id: int) -> List[Dict[str, object]]:
    """Every worker of the project whose trade resolves to foreman."""
    workers = (
        db.query(Worker)
        .filter(Worker.project_id == project_id)
        .order_by(Worker.name)
        .all()
    )
    rows: List[Dict[str, object]] = []
    for worker in workers:
        level = trade_level(worker.trade)
        if level is None and worker.trade:
            spaced = "".join(
                " " + ch if ch.isupper() else ch for ch in worker.trade
            ).strip()
            level = trade_level(spaced)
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
    """Foremen of the project — the checkbox source for the roster screen."""
    pid = _project_id_param(project_id)
    project_for_user(db, user, pid)
    return _foreman_rows(db, pid)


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
    inspections stay readable.  Any id that is unknown, belongs to another project
    or is not a foreman rejects the whole request — nothing is half written.
    """
    pid = _project_id_param(project_id or payload.project_id)
    project_for_user(db, user, pid, supervisor_only=True)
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
    project_for_user(db, user, pid, supervisor_only=True)
    removed = remove_from_roster(db, pid, worker_id)
    return {"project_id": pid, "worker_id": worker_id, "removed": removed}
