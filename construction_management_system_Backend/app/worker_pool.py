"""Explicit worker membership and manager-owned worker visibility."""
from typing import List
from sqlalchemy import and_, or_, select
from sqlalchemy.orm import Session

from app.models import Project, ProjectWorker, Worker


def project_worker_filter(project_id: int):
    # Legacy primary project stays valid for older clients and old fixtures.
    return or_(Worker.project_id == project_id, Worker.worker_id.in_(
        select(ProjectWorker.worker_id).where(ProjectWorker.project_id == project_id)
    ))


def get_project_workers(db: Session, project_id: int) -> List[Worker]:
    return (db.query(Worker).filter(project_worker_filter(project_id))
            .order_by(Worker.worker_id.desc()).all())


def worker_in_project(db: Session, worker: Worker, project_id: int) -> bool:
    if worker.project_id == project_id:
        return True
    return db.get(ProjectWorker, (project_id, worker.worker_id)) is not None


def manager_worker_filter(manager_id: int):
    owned_projects = select(Project.project_id).where(Project.manager_id == manager_id)
    member_ids = select(ProjectWorker.worker_id).where(ProjectWorker.project_id.in_(owned_projects))
    return or_(Worker.owner_manager_id == manager_id,
               and_(Worker.owner_manager_id.is_(None),
                    or_(Worker.project_id.in_(owned_projects), Worker.worker_id.in_(member_ids))))


def manager_owns_worker(db: Session, manager_id: int, worker_id: int) -> bool:
    return db.query(Worker.worker_id).filter(
        Worker.worker_id == worker_id, manager_worker_filter(manager_id)).first() is not None


def get_manager_workers(db: Session, manager_id: int) -> List[Worker]:
    return (db.query(Worker).filter(manager_worker_filter(manager_id))
            .order_by(Worker.worker_id.desc()).all())


def join_project(db: Session, worker: Worker, project_id: int) -> None:
    """Add membership in the caller's transaction without moving the worker."""
    if not worker_in_project(db, worker, project_id):
        db.add(ProjectWorker(project_id=project_id, worker_id=worker.worker_id))
        db.flush()
