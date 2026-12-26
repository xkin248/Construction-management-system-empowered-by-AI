"""Require a current project check-in before a worker uploads task work."""
from fastapi import HTTPException
from sqlalchemy.orm import Session

from app.models import AttendanceLog
from app.routers.attendance import _today_start

CHECK_IN_REQUIRED = "Check in to this project before uploading task work."


def require_task_check_in(db: Session, worker_id: int, project_id: int) -> None:
    active = (db.query(AttendanceLog.attendance_id)
              .filter(AttendanceLog.worker_id == worker_id,
                      AttendanceLog.project_id == project_id,
                      AttendanceLog.check_in_time >= _today_start(),
                      AttendanceLog.status == "checked_in",
                      AttendanceLog.check_out_time.is_(None))
              .with_for_update()
              .first())
    if active is None:
        raise HTTPException(status_code=403, detail=CHECK_IN_REQUIRED)
