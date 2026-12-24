from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from typing import List
from datetime import date, datetime, time as dtime

from app.database import Base, get_db
from app.models import Project, Worker, Task, AttendanceLog
from app.schemas import ProjectCreate, ProjectOut, DashboardKPI
from app.schemas import CurrentUser
from app.routers.auth import (
    project_for_user,
    require_any_authorized,
    require_site_manager,
)
from app.task_status import TERMINAL_TASK_STATUSES

router = APIRouter(tags=["🏗️ Project Management"])


def _derived_project_status(project) -> str:
    """Derive project.status from its task set (read-only, never persisted).

    Mirrors ai_task._recalc_project_status so list/detail responses never show
    a stale "planning" column for a project that already has tasks:
    - no tasks -> "planning"
    - tasks all completed -> "completed"
    - any other task set (pending-only / in_progress / mixed) -> "in_progress"
    """
    tasks = list(project.tasks or [])
    if not tasks:
        return "planning"
    if all((t.status or "").lower() in {"approved", "completed"} for t in tasks):
        return "completed"
    return "in_progress"


def _derived_project_progress(project) -> float:
    """Average real task progress instead of only counting completed rows."""
    tasks = list(project.tasks or [])
    if not tasks:
        return float(project.progress or 0.0)
    status_progress = {
        "pending": 0,
        "in_progress": 50,
        "submitted": 100,
        "approved": 100,
        "completed": 100,
        "rejected": 99,
    }
    values = []
    for task in tasks:
        raw = task.progress
        if raw is None:
            raw = status_progress.get((task.status or "pending").lower(), 0)
        try:
            values.append(max(0.0, min(100.0, float(raw))))
        except (TypeError, ValueError):
            values.append(0.0)
    return round(sum(values) / len(values), 1)


@router.get("/projects", response_model=List[ProjectOut])
def lp(user: CurrentUser = Depends(require_any_authorized), db=Depends(get_db)):
    query = db.query(Project)
    if user.user_type == "manager":
        query = query.filter(Project.manager_id == user.id)
    else:
        worker = db.get(Worker, user.id)
        if not worker or worker.project_id is None:
            return []
        query = query.filter(Project.project_id == worker.project_id)
    projects = query.order_by(Project.project_id.desc()).all()
    # Compute actual work progress. Submitted evidence counts as work done while
    # the status remains in-progress until a manager approves it.
    for p in projects:
        p.progress = _derived_project_progress(p)
        p.status = _derived_project_status(p)  # read-derived, not written back
    return projects

@router.post("/projects", response_model=ProjectOut)
def cp(
    d: ProjectCreate,
    user: CurrentUser = Depends(require_site_manager),
    db=Depends(get_db),
):
    p = Project(project_name=d.project_name.strip(), location_address=d.location_address.strip(),
                start_date=d.start_date, end_date=d.end_date,
                status=(d.status or "planning").strip().lower(),
                progress=min(max(d.progress or 0.0, 0.0), 100.0),
                # The authenticated manager owns new projects; accepting a
                # client-supplied id would allow cross-account project writes.
                manager_id=user.id,
                center_lat=d.center_lat, center_lng=d.center_lng,
                fence_radius=max(d.fence_radius or 5000.0, 50.0))
    db.add(p); db.commit(); db.refresh(p); return p

@router.get("/projects/{pid}", response_model=ProjectOut)
def gp(pid: int, user: CurrentUser = Depends(require_any_authorized), db=Depends(get_db)):
    p = project_for_user(db, user, pid)
    p.progress = _derived_project_progress(p)
    p.status = _derived_project_status(p)  # read-derived, not written back
    return p

@router.put("/projects/{pid}", response_model=ProjectOut)
def up(
    pid: int,
    d: ProjectCreate,
    user: CurrentUser = Depends(require_site_manager),
    db=Depends(get_db),
):
    p = project_for_user(db, user, pid, manager_only=True)
    p.project_name=d.project_name.strip(); p.location_address=d.location_address.strip()
    p.start_date=d.start_date; p.end_date=d.end_date
    p.status=(d.status or p.status).strip().lower()
    p.progress=min(max(d.progress or p.progress, 0.0), 100.0)
    # Project ownership is immutable through this endpoint.  Transfer requires
    # a future audited administrator workflow, not a client-provided id.
    p.center_lat=d.center_lat; p.center_lng=d.center_lng
    p.fence_radius=max(d.fence_radius or p.fence_radius, 50.0)
    db.commit(); db.refresh(p); return p

@router.delete("/projects/{pid}")
def dp(
    pid: int,
    user: CurrentUser = Depends(require_site_manager),
    db=Depends(get_db),
):
    project_for_user(db, user, pid, manager_only=True)
    # Serialize deletion against new foreign-key references on PostgreSQL.
    p = db.query(Project).filter(Project.project_id == pid).with_for_update().one_or_none()
    if p is None:
        raise HTTPException(status_code=404, detail="Project not found")
    # Preserve workers and field/audit records.  Do not rely on ORM cascades
    # (which may detach workers) or SQLite's optional foreign-key enforcement.
    for table in Base.metadata.tables.values():
        for column in table.columns:
            if any(fk.target_fullname == "projects.project_id" for fk in column.foreign_keys):
                if db.execute(select(column).where(column == pid).limit(1)).first() is not None:
                    raise HTTPException(
                        status_code=409,
                        detail="Project has associated records and cannot be deleted. Keep its tasks, workers, attendance and evidence safe.",
                    )
    try:
        db.delete(p)
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status_code=409, detail="Project has associated records and cannot be deleted.")
    return {"status":"ok","msg":"Deleted successfully"}

@router.get("/dashboard/kpi", response_model=DashboardKPI)
def kpi(user: CurrentUser = Depends(require_site_manager), db=Depends(get_db)):
    start = datetime.combine(date.today(), dtime.min)
    project_ids = [pid for (pid,) in db.query(Project.project_id).filter(
        Project.manager_id == user.id
    ).all()]
    return DashboardKPI(
        total_projects=len(project_ids),
        ongoing_projects=db.query(Project).filter(Project.manager_id == user.id, Project.status=="in_progress").count(),
        completed_projects=db.query(Project).filter(Project.manager_id == user.id, Project.status=="completed").count(),
        total_workers=db.query(Worker).filter(Worker.project_id.in_(project_ids)).count(),
        today_attendance=db.query(AttendanceLog).filter(AttendanceLog.project_id.in_(project_ids), AttendanceLog.check_in_time>=start).count(),
        pending_tasks=db.query(Task).filter(Task.project_id.in_(project_ids), Task.status.in_(["pending","in_progress"])).count(),
        completed_tasks=db.query(Task).filter(
            Task.project_id.in_(project_ids),
            Task.status.in_(TERMINAL_TASK_STATUSES),
        ).count(),
        in_progress_tasks=db.query(Task).filter(Task.project_id.in_(project_ids), Task.status=="in_progress").count(),
    )
