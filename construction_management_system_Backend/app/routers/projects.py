from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy import func, or_, select
from sqlalchemy.orm import Session
from sqlalchemy.exc import IntegrityError
from typing import List
from datetime import date, datetime, time as dtime

from app.database import get_db
from app.project_deletion import delete_project_records
from app.models import Project, Worker, Task, TaskWorker, AttendanceLog, InspectionWorker, ProjectWorker
from app.worker_pool import manager_owns_worker, manager_worker_filter, worker_in_project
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
        if not worker:
            return []
        membership_ids = select(ProjectWorker.project_id).where(ProjectWorker.worker_id == worker.worker_id)
        query = query.filter(or_(Project.project_id == worker.project_id, Project.project_id.in_(membership_ids)))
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


@router.post("/projects/{pid}/workers/{wid}")
def add_project_worker(pid: int, wid: int, user: CurrentUser = Depends(require_site_manager), db: Session = Depends(get_db)):
    project_for_user(db, user, pid, manager_only=True)
    worker = db.query(Worker).filter(Worker.worker_id == wid).with_for_update().first()
    if not worker:
        raise HTTPException(404, "Worker does not exist")
    if not manager_owns_worker(db, user.id, wid):
        raise HTTPException(403, "This worker is not managed by you")
    if worker.owner_manager_id is None:
        worker.owner_manager_id = user.id
    if not db.get(ProjectWorker, (pid, wid)):
        db.add(ProjectWorker(project_id=pid, worker_id=wid))
    if worker.project_id is None:
        worker.project_id = pid
    db.commit()
    return {"status": "ok", "project_id": pid, "worker_id": wid}


@router.delete("/projects/{pid}/workers/{wid}")
def remove_project_worker(pid: int, wid: int, user: CurrentUser = Depends(require_site_manager), db: Session = Depends(get_db)):
    project_for_user(db, user, pid, manager_only=True)
    worker = db.query(Worker).filter(Worker.worker_id == wid).with_for_update().first()
    if not worker:
        raise HTTPException(404, "Worker does not exist")
    if not manager_owns_worker(db, user.id, wid):
        raise HTTPException(403, "This worker is not managed by you")
    if not worker_in_project(db, worker, pid):
        raise HTTPException(404, "Worker is not in this project")
    active_links = select(TaskWorker.task_id).where(TaskWorker.worker_id == wid)
    active_task = db.query(Task.task_id).filter(
        Task.project_id == pid, or_(Task.status.is_(None), ~func.lower(Task.status).in_(TERMINAL_TASK_STATUSES)),
        or_(Task.assigned_worker_id == wid, Task.completion_assignee_worker_id == wid, Task.task_id.in_(active_links)),
    ).first()
    active_attendance = db.query(AttendanceLog.attendance_id).filter_by(project_id=pid, worker_id=wid, status="checked_in").first()
    active_roster = db.query(InspectionWorker.id).filter_by(project_id=pid, worker_id=wid, is_active=True).first()
    if active_task or active_attendance or active_roster:
        raise HTTPException(409, "Remove the worker from open tasks and inspection rosters and close active attendance first")
    if worker.owner_manager_id is None:
        worker.owner_manager_id = user.id
    membership = db.get(ProjectWorker, (pid, wid))
    if membership:
        db.delete(membership)
    if worker.project_id == pid:
        replacement = (db.query(ProjectWorker.project_id).filter(
            ProjectWorker.worker_id == wid, ProjectWorker.project_id != pid
        ).order_by(ProjectWorker.project_id).first())
        worker.project_id = replacement[0] if replacement else None
    db.commit()
    return {"status": "ok", "project_id": pid, "worker_id": wid}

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
    try:
        queued = delete_project_records(db, p)
    except IntegrityError:
        db.rollback()
        raise HTTPException(status_code=409, detail="Project changed while deleting. Please try again.")
    except ValueError:
        db.rollback()
        raise HTTPException(status_code=409, detail="Project contains an unsafe file path; contact support.")
    return {"status": "ok", "msg": "Project deleted; stored files are queued for cleanup", "objects_queued": queued}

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
        total_workers=db.query(Worker).filter(manager_worker_filter(user.id)).count(),
        today_attendance=db.query(AttendanceLog).filter(AttendanceLog.project_id.in_(project_ids), AttendanceLog.check_in_time>=start).count(),
        pending_tasks=db.query(Task).filter(Task.project_id.in_(project_ids), Task.status.in_(["pending","in_progress"])).count(),
        completed_tasks=db.query(Task).filter(
            Task.project_id.in_(project_ids),
            Task.status.in_(TERMINAL_TASK_STATUSES),
        ).count(),
        in_progress_tasks=db.query(Task).filter(Task.project_id.in_(project_ids), Task.status=="in_progress").count(),
    )
