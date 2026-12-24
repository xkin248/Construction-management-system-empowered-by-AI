from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from typing import List, Optional
from datetime import date, datetime

from app.database import get_db
from app.models import Worker, AttendanceLog, Project, ProjectWorker
from app.worker_pool import get_project_workers, manager_worker_filter, manager_owns_worker
from app.schemas import WorkerCreate, WorkerOut, WorkerWithStatus
from app.schemas import CurrentUser, SkillLevelChangeIn, SkillLevelChangeOut
from app.routers.auth import project_for_user, require_any_authorized, require_site_manager
from app.trade_levels import TRADE_LEVELS, trade_level

router = APIRouter(tags=["👷 Workers"])


def _today_start():
    t = date.today()
    return datetime(t.year, t.month, t.day)


def _with_status(w: Worker, db: Session, project_id: Optional[int] = None) -> WorkerWithStatus:
    query = db.query(AttendanceLog).filter(
        AttendanceLog.worker_id == w.worker_id,
        AttendanceLog.check_in_time >= _today_start(),
    )
    if project_id is not None:
        query = query.filter(AttendanceLog.project_id == project_id)
    a = query.order_by(AttendanceLog.attendance_id.desc()).first()

    status = "absent"
    hours = None
    if a and a.status in ("checked_in", "checked_out"):
        # Late = checked in after the project's configured late threshold (default 07:30).
        status = "present"
        if a.check_in_time and a.check_in_time.strftime("%H:%M") > "07:30":
            status = "late"
        if a.check_in_time and a.check_out_time:
            hours = round((a.check_out_time - a.check_in_time).total_seconds() / 3600, 1)

    out = WorkerWithStatus.model_validate(w)
    out.today_status = status
    out.check_in_time = a.check_in_time if a else None
    out.check_out_time = a.check_out_time if a else None
    out.hours_today = hours
    return out


@router.get("/workers", response_model=List[WorkerWithStatus])
def list_workers(
    project_id: Optional[int] = None,
    user: CurrentUser = Depends(require_site_manager),
    db: Session = Depends(get_db),
):
    if project_id:
        project_for_user(db, user, project_id, manager_only=True)
        workers = get_project_workers(db, project_id)
    else:
        workers = db.query(Worker).filter(manager_worker_filter(user.id)).order_by(Worker.worker_id.desc()).all()
    return [_with_status(w, db, project_id) for w in workers]


@router.post("/workers", response_model=WorkerOut)
def create_worker(
    d: WorkerCreate,
    user: CurrentUser = Depends(require_site_manager),
    db: Session = Depends(get_db),
):
    if d.project_id:
        project_for_user(db, user, d.project_id, manager_only=True)
    data = d.model_dump()
    # Auto-assign project when none was chosen: fall back to the first project.
    if data.get("project_id") is None:
        first_p = db.query(Project).filter(
            Project.manager_id == user.id
        ).order_by(Project.project_id.asc()).first()
        data["project_id"] = first_p.project_id if first_p else None
    w = Worker(**data, owner_manager_id=user.id)
    db.add(w)
    db.flush()
    if w.project_id:
        db.add(ProjectWorker(project_id=w.project_id, worker_id=w.worker_id))
    db.commit()
    db.refresh(w)
    return w


@router.get("/workers/{wid}", response_model=WorkerWithStatus)
def get_worker(
    wid: int,
    user: CurrentUser = Depends(require_any_authorized),
    db: Session = Depends(get_db),
):
    w = db.query(Worker).get(wid)
    if not w:
        raise HTTPException(404, "Worker does not exist")
    if user.user_type == "worker":
        if user.id != w.worker_id:
            raise HTTPException(403, "You may only view your own worker profile")
    elif not manager_owns_worker(db, user.id, wid):
        raise HTTPException(403, "This worker is not managed by you")
    return _with_status(w, db)


@router.put("/workers/{wid}", response_model=WorkerOut)
def update_worker(
    wid: int,
    d: WorkerCreate,
    user: CurrentUser = Depends(require_site_manager),
    db: Session = Depends(get_db),
):
    w = db.query(Worker).get(wid)
    if not w:
        raise HTTPException(404, "Worker does not exist")
    if not manager_owns_worker(db, user.id, wid):
        raise HTTPException(403, "This worker is not managed by you")
    if d.project_id:
        project_for_user(db, user, d.project_id, manager_only=True)
    if w.project_id and not db.get(ProjectWorker, (w.project_id, w.worker_id)):
        db.add(ProjectWorker(project_id=w.project_id, worker_id=w.worker_id))
    for k, v in d.model_dump().items():
        setattr(w, k, v)
    if w.owner_manager_id is None:
        w.owner_manager_id = user.id
    if w.project_id and not db.get(ProjectWorker, (w.project_id, w.worker_id)):
        db.add(ProjectWorker(project_id=w.project_id, worker_id=w.worker_id))
    db.commit()
    db.refresh(w)
    return w


@router.delete("/workers/{wid}")
def delete_worker(
    wid: int,
    user: CurrentUser = Depends(require_site_manager),
    db: Session = Depends(get_db),
):
    w = db.query(Worker).get(wid)
    if not w:
        raise HTTPException(404, "Worker does not exist")
    if not manager_owns_worker(db, user.id, wid):
        raise HTTPException(403, "This worker is not managed by you")
    # Ending a worker's access must also end their sessions. The counter is bumped
    # (and flushed) before the row disappears, so any token already handed out is
    # rejected by the auth dependency instead of staying valid until it expires.
    # This DELETE is currently the only "remove worker" path in the API; project
    # re-assignment through PUT /workers/{wid} keeps the same account and does not
    # invalidate the session.
    w.token_version = int(w.token_version or 0) + 1
    db.flush()
    db.query(ProjectWorker).filter(ProjectWorker.worker_id == wid).delete(synchronize_session=False)
    db.delete(w)
    db.commit()
    return {"status": "ok", "msg": "Deleted successfully"}


# ────────────────── Skill level (promote / demote) ──────────────────
# The manager's Attendance page moves a worker exactly one level along the
# four-level ladder. The ladder itself lives in app/trade_levels.py so this
# endpoint cannot drift from the AI matcher / validation vocabulary, and the
# path is fixed because the Flutter build was written against it.
@router.patch(
    "/manager/workers/{worker_id}/skill-level",
    response_model=SkillLevelChangeOut,
)
def change_worker_skill_level(
    worker_id: int,
    d: SkillLevelChangeIn,
    user: CurrentUser = Depends(require_site_manager),
    db: Session = Depends(get_db),
):
    w = db.query(Worker).get(worker_id)
    if not w:
        raise HTTPException(404, "Worker does not exist")
    # Same project boundary as every other manager worker action: a worker
    # that belongs to no project of this manager is not reachable at all.
    if not manager_owns_worker(db, user.id, worker_id):
        raise HTTPException(403, "This worker is not managed by you")

    current_level = trade_level(w.trade)
    if current_level is None:
        raise HTTPException(
            422,
            "Worker skill level is not set to one of the four levels "
            f"({', '.join(TRADE_LEVELS)}), so it cannot be changed",
        )
    index = TRADE_LEVELS.index(current_level)
    step = 1 if d.direction == "promote" else -1
    target = index + step
    if target >= len(TRADE_LEVELS):
        raise HTTPException(
            422, "Foreman is already the highest skill level and cannot be promoted"
        )
    if target < 0:
        raise HTTPException(
            422, "General worker is already the lowest skill level and cannot be demoted"
        )

    w.trade = TRADE_LEVELS[target]
    db.commit()
    db.refresh(w)
    return SkillLevelChangeOut(
        worker_id=w.worker_id,
        name=w.name,
        trade=w.trade,
        previous_trade=current_level,
    )
