"""Notification write-path tests.

The supervisor notification feed used to be read-only in practice: the
``Notification`` table had readers (list / unread-count / mark-read) but the
``notify_*`` helpers in ``app.notification_service`` were never called, and the
``/ws/notifications`` socket had no producer. These tests pin the two triggers
that still exist after the Issue / DailyReport retirement:

1. a check-in outside the geofence -> attendance alert for the supervisor
2. the background sweeper -> ``task_overdue`` rows, deduped to one per subject
   per day
"""
import datetime as dt

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.database import get_db
from app.models import (
    Notification,
    NotificationSetting,
    Project,
    Supervisor,
    Task,
    Worker,
)
from app.routers.attendance import router as attendance_router
from app.routers.auth import mk_tok
from app import scheduler


# ── seed helpers ────────────────────────────────────────────────────────────

def make_supervisor(db, email="boss@buildsmart.com"):
    s = Supervisor(full_name="Boss", email=email, password_hash="x", role="site_supervisor")
    db.add(s)
    db.commit()
    db.refresh(s)
    return s


def make_project(db, supervisor_id, name="Project A", lat=3.1390, lng=101.6869, radius=500.0):
    p = Project(
        project_name=name,
        location_address="123 Jalan Test",
        supervisor_id=supervisor_id,
        center_lat=lat,
        center_lng=lng,
        fence_radius=radius,
    )
    db.add(p)
    db.commit()
    db.refresh(p)
    return p


def make_worker(db, project_id, name="Ali", email="ali@site.com", officer=False):
    w = Worker(
        name=name,
        project_id=project_id,
        email=email,
        password_hash="x",
        role="worker",
        is_safety_officer=officer,
        has_safety_training=officer,
    )
    db.add(w)
    db.commit()
    db.refresh(w)
    return w


@pytest.fixture()
def api(session_factory):
    """Minimal app exposing the router under test."""
    app = FastAPI(title="test")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    app.include_router(attendance_router, prefix="/api")
    return TestClient(app)


# ── 1. attendance alert on a geofence rejection ─────────────────────────────

def test_check_in_outside_geofence_alerts_supervisor(db, api):
    sup = make_supervisor(db)
    project = make_project(db, sup.supervisor_id, radius=100.0)
    worker = make_worker(db, project.project_id)

    headers = {"Authorization": f"Bearer {mk_tok('ali@site.com', 'worker')}"}
    resp = api.post(
        "/api/attendance/worker/check-in",
        json={
            "project_id": project.project_id,
            "lat": 0.0,
            "lng": 0.0,
            # The check-in route validates the selfie before evaluating the
            # geofence; use the smallest JPEG-signature test payload so this
            # test reaches the intended outside-fence branch.
            "photo_base64": "/9j/",
        },
        headers=headers,
    )
    assert resp.status_code == 400, resp.text
    assert "geofence" in resp.json()["detail"]

    rows = db.query(Notification).filter(Notification.notification_type == "attendance").all()
    assert len(rows) == 1
    assert rows[0].supervisor_id == sup.supervisor_id
    assert worker.name in rows[0].content
    assert rows[0].related_entity_id == worker.worker_id


def test_check_in_inside_geofence_sends_no_alert(db, api):
    sup = make_supervisor(db)
    project = make_project(db, sup.supervisor_id, radius=5000.0)
    make_worker(db, project.project_id)

    headers = {"Authorization": f"Bearer {mk_tok('ali@site.com', 'worker')}"}
    resp = api.post(
        "/api/attendance/worker/check-in",
        json={
            "project_id": project.project_id,
            "lat": project.center_lat,
            "lng": project.center_lng,
            "photo_base64": "/9j/",
        },
        headers=headers,
    )
    assert resp.status_code == 200, resp.text
    assert db.query(Notification).filter(Notification.notification_type == "attendance").count() == 0


# ── 2. sweeper: overdue tasks ───────────────────────────────────────────────

def test_sweeper_flags_overdue_task_once_per_day(db):
    sup = make_supervisor(db)
    project = make_project(db, sup.supervisor_id)
    task = Task(
        task_name="Pour slab",
        project_id=project.project_id,
        status="pending",
        priority="high",
        due_date=dt.date.today() - dt.timedelta(days=3),
    )
    db.add(task)
    db.commit()

    assert scheduler.sweep_overdue_tasks(db) == 1
    rows = db.query(Notification).filter(Notification.notification_type == "task_overdue").all()
    assert len(rows) == 1
    assert rows[0].related_entity_id == task.task_id
    assert "3 day(s) overdue" in rows[0].content

    # Second sweep on the same day must not duplicate the alert.
    assert scheduler.sweep_overdue_tasks(db) == 0
    assert db.query(Notification).filter(Notification.notification_type == "task_overdue").count() == 1


def test_sweeper_ignores_completed_and_future_tasks(db):
    sup = make_supervisor(db)
    project = make_project(db, sup.supervisor_id)
    db.add_all([
        Task(
            task_name="Done already",
            project_id=project.project_id,
            status="completed",
            due_date=dt.date.today() - dt.timedelta(days=5),
        ),
        Task(
            task_name="Due next week",
            project_id=project.project_id,
            status="pending",
            due_date=dt.date.today() + dt.timedelta(days=7),
        ),
    ])
    db.commit()

    assert scheduler.sweep_overdue_tasks(db) == 0
    assert db.query(Notification).count() == 0


# ── 3. settings switch actually suppresses the write ────────────────────────

def test_disabled_switch_suppresses_notification(db):
    sup = make_supervisor(db)
    project = make_project(db, sup.supervisor_id)
    task = Task(
        task_name="Pump test",
        project_id=project.project_id,
        status="pending",
        due_date=dt.date.today() - dt.timedelta(days=1),
    )
    db.add(task)
    db.add(NotificationSetting(supervisor_id=sup.supervisor_id, notif_task_overdue=False))
    db.commit()

    assert scheduler.sweep_overdue_tasks(db) == 0
    assert db.query(Notification).count() == 0
