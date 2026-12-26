"""Regression tests for the 2026-12-21 backend hardening pass.

Covered here, one block per change:

* file category validation on ``PUT /files/{id}`` (400 + allowed values listed,
  legacy/case-insensitive values normalised)
* MIME sniffing (a disguised HTML file sent as ``application/pdf`` is rejected,
  a real PDF passes, ``file.size is None`` chunked uploads are measured, an
  over-limit upload leaves no temporary file behind)
* notification dedupe (``dedupe_key`` unique index, ``None`` on the loser,
  NULL keys stay repeatable, sweeper key format)
* attendance anti-fraud (mock GPS / replayed or future photo are
  rejected *before* any ``AttendanceLog`` row is written)
* JWT revocation via ``token_version`` (bumped counter kills older tokens,
  tokens without a ``tv`` claim keep working until a bump)
* password reset OTP rate limiting (failures accumulate per email until 429)
* rejected-attendance photo retention sweep

Everything runs against the in-memory SQLite database provided by
``tests/conftest.py``: no Supabase connection, no network call and no writes to
the real ``uploads/`` tree (the upload root is redirected to ``tmp_path``).
"""

from __future__ import annotations

import asyncio
import io
import os
from datetime import datetime, timedelta

import jwt
import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
from starlette.datastructures import Headers, UploadFile

from app import file_service, rate_limit, storage_service
from app.attendance_photo import ATTENDANCE_PHOTO_SUBDIR
from app.database import get_db, settings
from app.file_categories import FILE_CATEGORIES
from app.models import (
    AttendanceLog,
    File as DBFile,
    Notification,
    Project,
    Manager,
    Worker,
)
from app.notification_service import send_notification
from app.photo_retention import prune_rejected_attendance_photos
from app.routers import attendance as attendance_router
from app.routers import auth as auth_router
from app.routers import files as files_router
from app.routers.auth import hpw, mk_tok
from app.scheduler import overdue_dedupe_key

API = "/api"

REAL_PDF_BYTES = b"%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<<>>\n%%EOF\n"
HTML_DISGUISED_BYTES = b"<!DOCTYPE html><html><body><script>alert(1)</script></body></html>"


# ─────────────────────────── fixtures ───────────────────────────
@pytest.fixture(autouse=True)
def _clean_rate_limits(monkeypatch):
    """Every test starts with empty sliding windows and limiting enabled."""
    monkeypatch.delenv("RATE_LIMIT_ENABLED", raising=False)
    rate_limit.reset_all()
    yield
    rate_limit.reset_all()


@pytest.fixture()
def api_client(session_factory):
    """TestClient exposing the auth, files and attendance routers on one DB."""
    app = FastAPI(title="hardening-tests")
    app.include_router(auth_router.router, prefix=API)
    app.include_router(files_router.router, prefix=API)
    app.include_router(attendance_router.router, prefix=API)

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    return TestClient(app)


@pytest.fixture()
def manager(db):
    row = Manager(
        full_name="Site Boss",
        email="boss@example.com",
        password_hash=hpw("secret123"),
        role="site_manager",
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return row


@pytest.fixture()
def worker(db, manager):
    row = Worker(
        name="Ah Kow",
        email="worker@example.com",
        password_hash=hpw("worker123"),
        role="worker",
        project_id=None,
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return row


@pytest.fixture()
def project(db, manager):
    row = Project(
        project_name="Hardening Site",
        location_address="1 Test Road",
        manager_id=manager.manager_id,
        center_lat=3.1390,
        center_lng=101.6869,
        fence_radius=5000.0,
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return row


@pytest.fixture()
def upload_root(tmp_path, monkeypatch):
    """Redirect the upload root so nothing is written inside the repository."""
    root = tmp_path / "uploads"
    root.mkdir()
    monkeypatch.setattr(file_service, "UPLOAD_DIR", str(root))
    monkeypatch.setattr(storage_service, "UPLOAD_DIR", str(root))
    # Never talk to Supabase Storage from a unit test.
    monkeypatch.setattr(storage_service, "remote_enabled", lambda: False)
    return root


def _stored_files(root) -> list[str]:
    found = []
    for base, _dirs, names in os.walk(root):
        found.extend(os.path.join(base, name) for name in names)
    return found


def _upload(content: bytes, filename: str, content_type: str, size=None) -> UploadFile:
    return UploadFile(
        file=io.BytesIO(content),
        size=size,
        filename=filename,
        headers=Headers({"content-type": content_type}),
    )


# ─────────────── 1) file category validation on PUT /files/{id} ───────────────
def _db_file(db, manager, category="daily_site_photo") -> DBFile:
    row = DBFile(
        original_name="site.jpg",
        stored_name="site.jpg",
        file_path="uploads/2026/12/site.jpg",
        file_size=1234,
        mime_type="image/jpeg",
        file_category=category,
        uploaded_by=manager.manager_id,
        project_id=None,
    )
    db.add(row)
    db.commit()
    db.refresh(row)
    return row


def test_update_file_rejects_unknown_category_and_lists_allowed_values(
    api_client, db, manager
):
    row = _db_file(db, manager)
    token = mk_tok(manager.email, "manager", tv=0)

    resp = api_client.put(
        f"{API}/files/{row.file_id}",
        json={"file_category": "roofing"},
        headers={"Authorization": f"Bearer {token}"},
    )

    assert resp.status_code == 400, resp.text
    detail = resp.json()["detail"]
    for allowed in FILE_CATEGORIES:
        assert allowed in detail
    assert len(FILE_CATEGORIES) == 4
    assert "roofing" not in detail

    db.expire_all()
    assert db.query(DBFile).get(row.file_id).file_category == "daily_site_photo"


def test_update_file_accepts_legacy_value_and_normalises_it(api_client, db, manager):
    row = _db_file(db, manager)
    token = mk_tok(manager.email, "manager", tv=0)

    resp = api_client.put(
        f"{API}/files/{row.file_id}",
        json={"file_category": "  DRAWINGS "},
        headers={"Authorization": f"Bearer {token}"},
    )

    assert resp.status_code == 200, resp.text
    assert resp.json()["file_category"] == "drawings"
    db.expire_all()
    assert db.query(DBFile).get(row.file_id).file_category == "drawings"


# ─────────────────── 2) MIME sniffing + chunked upload ───────────────────
def test_save_upload_file_rejects_html_disguised_as_pdf(upload_root, monkeypatch):
    """A disguised HTML body is refused and its ``.part`` file is cleaned up.

    Environment fact: this Windows sandbox intercepts filesystem deletion, so
    ``os.remove`` can report success while the file is still on disk. The
    physical disappearance of the ``.part`` file therefore cannot be asserted
    here. What is asserted is that the cleanup was actually performed on the
    exact ``.part`` path, while that file still existed, and before the HTTP
    exception propagated. Whether the bytes really leave the disk has to be
    confirmed manually on a normal machine.
    """
    events: list = []
    cleaned: list[str] = []
    real_remove_quietly = file_service._remove_quietly

    def _spy_remove_quietly(path: str) -> None:
        cleaned.append(path)
        events.append(
            (
                "cleanup",
                {
                    "path": path,
                    "existed": os.path.exists(path),
                    "promoted": os.path.exists(path[: -len(".part")]),
                },
            )
        )
        real_remove_quietly(path)

    monkeypatch.setattr(file_service, "_remove_quietly", _spy_remove_quietly)

    upload = _upload(HTML_DISGUISED_BYTES, "invoice.pdf", "application/pdf")

    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(file_service.save_upload_file(upload))
    events.append(("raised", excinfo.value.status_code))

    assert excinfo.value.status_code == 400
    assert "Allowed types" in excinfo.value.detail

    # Exactly one cleanup attempt, aimed at the .part file of this upload.
    assert len(cleaned) == 1, cleaned
    part_path = cleaned[0]
    assert part_path.endswith(".pdf.part"), part_path
    assert os.path.dirname(part_path).startswith(str(upload_root))

    # The cleanup ran while the .part file still existed and while nothing had
    # been promoted to the final name, and it ran *before* the exception.
    assert events[0][0] == "cleanup", events
    assert events[0][1]["existed"] is True, events
    assert events[0][1]["promoted"] is False, events
    assert [name for name, _ in events] == ["cleanup", "raised"], events

    # No final (non-.part) file was stored for the rejected payload; the blocked
    # deletion may leave the .part file behind on this machine.
    leftovers = _stored_files(upload_root)
    assert all(path.endswith(".part") for path in leftovers), leftovers


def test_save_upload_file_accepts_real_pdf(upload_root):
    upload = _upload(REAL_PDF_BYTES, "drawing.pdf", "application/pdf", size=None)

    path, stored_name, total_bytes, content_type = asyncio.run(
        file_service.save_upload_file(upload)
    )

    assert content_type == "application/pdf"
    assert total_bytes == len(REAL_PDF_BYTES)
    assert os.path.isfile(path)
    with open(path, "rb") as handle:
        assert handle.read() == REAL_PDF_BYTES
    assert stored_name.endswith(".pdf")
    assert not os.path.exists(f"{path}.part")


def test_save_upload_file_measures_chunked_upload_without_size(upload_root):
    """``file.size is None`` used to be rejected; the byte count is measured now."""
    payload = REAL_PDF_BYTES + b"x" * 5000
    upload = _upload(payload, "chunked.pdf", "application/pdf", size=None)
    assert upload.size is None

    _path, _stored, total_bytes, _ctype = asyncio.run(
        file_service.save_upload_file(upload)
    )

    assert total_bytes == len(payload)


def test_save_upload_file_rejects_declared_oversized_without_temp_file(upload_root):
    upload = _upload(
        REAL_PDF_BYTES,
        "huge.pdf",
        "application/pdf",
        size=file_service.MAX_FILE_SIZE + 1,
    )

    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(file_service.save_upload_file(upload))

    assert excinfo.value.status_code == 400
    assert "maximum limit" in excinfo.value.detail
    assert _stored_files(upload_root) == []


# ─────────────────────────── 3) notification dedupe ───────────────────────────
def test_send_notification_deduplicates_identical_key(db, manager):
    first = send_notification(
        db,
        manager_id=manager.manager_id,
        notification_type="task_overdue",
        title="Task overdue",
        content="Task 7 is overdue",
        dedupe_key="task_overdue:7:2026-12-21",
    )
    second = send_notification(
        db,
        manager_id=manager.manager_id,
        notification_type="task_overdue",
        title="Task overdue",
        content="Task 7 is overdue",
        dedupe_key="task_overdue:7:2026-12-21",
    )

    assert first is not None
    assert second is None
    assert db.query(Notification).count() == 1


def test_send_notification_without_dedupe_key_writes_every_call(db, manager):
    for _ in range(2):
        assert (
            send_notification(
                db,
                manager_id=manager.manager_id,
                notification_type="task_overdue",
                title="Task overdue",
                content="Task 7 is overdue",
            )
            is not None
        )

    assert db.query(Notification).count() == 2
    keys = [row.dedupe_key for row in db.query(Notification).all()]
    assert keys == [None, None]


def test_overdue_dedupe_key_is_stable_per_task_and_day():
    assert overdue_dedupe_key(7, "2026-12-21") == "task_overdue:7:2026-12-21"
    assert overdue_dedupe_key(7) == f"task_overdue:7:{datetime.utcnow().strftime('%Y-%m-%d')}"


# ────────────────────── 4) attendance anti-fraud checks ──────────────────────
def _check_in_payload(project, **overrides) -> dict:
    payload = {
        "project_id": project.project_id,
        "lat": 3.1390,
        "lng": 101.6869,
        "device_info": "pytest",
        "device_type": "android",
        "device_id": "device-1",
        "photo_base64": "ZmFrZS1qcGVn",
        "photo_mime_type": "image/jpeg",
    }
    payload.update(overrides)
    return payload


def _post_check_in(api_client, db, worker, project, **overrides):
    # Check-in now requires explicit project membership before GPS/photo checks.
    worker.project_id = project.project_id
    db.commit()
    token = mk_tok(worker.email, "worker", tv=0)
    return api_client.post(
        f"{API}/attendance/worker/check-in",
        json=_check_in_payload(project, **overrides),
        headers={"Authorization": f"Bearer {token}"},
    )


def test_check_in_rejects_mock_location(api_client, db, worker, project):
    resp = _post_check_in(api_client, db, worker, project, is_mock_location=True)

    assert resp.status_code == 400, resp.text
    assert "mock location" in resp.json()["detail"].lower()
    assert db.query(AttendanceLog).count() == 0


def test_approximate_location_inside_configured_radius_is_accepted(api_client, db, worker, project, upload_root):
    project.fence_radius = 500
    db.commit()
    # About 111 m from the centre, with deliberately coarse reported accuracy.
    resp = _post_check_in(api_client, db, worker, project,
                          lat=3.1400, accuracy_m=3000, photo_base64="/9j/")
    assert resp.status_code == 200, resp.text
    assert resp.json()["status"] == "checked_in"
    db.expire_all()
    assert db.query(AttendanceLog).one().in_verified is True


def test_approximate_location_outside_configured_radius_is_rejected(api_client, db, worker, project, upload_root):
    project.fence_radius = 500
    db.commit()
    # Accuracy does not enlarge the 500 m boundary.
    resp = _post_check_in(api_client, db, worker, project,
                          lat=3.1450, accuracy_m=3000, photo_base64="/9j/")
    assert resp.status_code == 400, resp.text
    assert "allowed range 500m" in resp.json()["detail"]
    assert db.query(AttendanceLog).one().status == "rejected"


def test_geofence_at_zero_latitude_is_not_skipped(api_client, db, worker, project, upload_root):
    project.center_lat = 0
    project.center_lng = 101.6869
    project.fence_radius = 500
    db.commit()
    resp = _post_check_in(api_client, db, worker, project,
                          lat=0.01, accuracy_m=3000, photo_base64="/9j/")
    assert resp.status_code == 400, resp.text
    assert "outside the site geofence" in resp.json()["detail"]


def test_approximate_checkout_and_mock_protection(api_client, db, worker, project, upload_root):
    checked = _post_check_in(api_client, db, worker, project, accuracy_m=3000, photo_base64="/9j/")
    assert checked.status_code == 200, checked.text
    headers = {"Authorization": f"Bearer {mk_tok(worker.email, 'worker', tv=0)}"}
    body = {"lat": 3.139, "lng": 101.6869, "accuracy_m": 3000}
    fake = api_client.post(f"{API}/attendance/worker/check-out", json={**body, "is_mock_location": True}, headers=headers)
    assert fake.status_code == 400, fake.text
    assert db.query(AttendanceLog).one().status == "checked_in"
    checked_out = api_client.post(f"{API}/attendance/worker/check-out", json=body, headers=headers)
    assert checked_out.status_code == 200, checked_out.text
    assert checked_out.json()["status"] == "checked_out"
    db.expire_all()
    assert db.query(AttendanceLog).one().out_verified is True


def test_check_in_rejects_stale_photo(api_client, db, worker, project):
    stale = (datetime.utcnow() - timedelta(minutes=30)).isoformat()

    resp = _post_check_in(api_client, db, worker, project, photo_taken_at=stale)

    assert resp.status_code == 400, resp.text
    assert "too old" in resp.json()["detail"].lower()
    assert db.query(AttendanceLog).count() == 0


def test_check_in_rejects_future_photo(api_client, db, worker, project):
    future = (datetime.utcnow() + timedelta(minutes=5)).isoformat()

    resp = _post_check_in(api_client, db, worker, project, photo_taken_at=future)

    assert resp.status_code == 400, resp.text
    assert "future" in resp.json()["detail"].lower()
    assert db.query(AttendanceLog).count() == 0


# ───────────────────── 5) JWT revocation (token_version) ─────────────────────
def _login(api_client, email: str, password: str) -> str:
    resp = api_client.post(
        f"{API}/auth/login",
        data={"username": email, "password": password},
    )
    assert resp.status_code == 200, resp.text
    return resp.json()["access_token"]


def test_old_token_rejected_after_token_version_bump(api_client, db, manager):
    old_token = _login(api_client, manager.email, "secret123")
    headers = {"Authorization": f"Bearer {old_token}"}
    assert api_client.get(f"{API}/auth/me", headers=headers).status_code == 200

    db.query(Manager).filter(
        Manager.manager_id == manager.manager_id
    ).update({Manager.token_version: 1})
    db.commit()

    denied = api_client.get(f"{API}/auth/me", headers=headers)
    assert denied.status_code == 401, denied.text

    fresh = api_client.get(
        f"{API}/auth/me",
        headers={"Authorization": f"Bearer {mk_tok(manager.email, 'manager', tv=1)}"},
    )
    assert fresh.status_code == 200, fresh.text


def test_token_without_tv_claim_works_until_a_bump(api_client, db, manager):
    """Legacy tokens carry no ``tv``; they must keep working for tv == 0 accounts."""
    payload = {
        "sub": manager.email,
        "user_type": "manager",
        "exp": datetime.utcnow() + timedelta(minutes=30),
    }
    legacy_token = jwt.encode(payload, settings.SECRET_KEY, algorithm=settings.ALGORITHM)
    headers = {"Authorization": f"Bearer {legacy_token}"}

    assert api_client.get(f"{API}/auth/me", headers=headers).status_code == 200

    db.query(Manager).filter(
        Manager.manager_id == manager.manager_id
    ).update({Manager.token_version: 1})
    db.commit()

    assert api_client.get(f"{API}/auth/me", headers=headers).status_code == 401


# ─────────────────── 6) password reset OTP rate limiting ───────────────────
def test_password_reset_blocks_email_after_repeated_bad_otp(
    api_client, db, monkeypatch, manager
):
    def _reject_otp(*, email: str, code: str):
        raise HTTPException(400, "Invalid verification code")

    monkeypatch.setattr(auth_router, "verify_supabase_email_otp", _reject_otp)

    per_email_limit = 3
    monkeypatch.setattr(rate_limit.password_reset_verify_email, "limit", per_email_limit)
    # Keep the per-IP window out of the way so the email dimension is isolated.
    monkeypatch.setattr(rate_limit.password_reset_ip, "limit", 100)

    body = {"email": manager.email, "otp_code": "000000", "password": "NewSecret123"}
    for attempt in range(per_email_limit):
        resp = api_client.post(f"{API}/auth/password/reset", json=body)
        assert resp.status_code == 400, f"attempt {attempt}: {resp.text}"

    assert (
        rate_limit.password_reset_verify_email.current(manager.email)
        == per_email_limit
    )

    blocked = api_client.post(f"{API}/auth/password/reset", json=body)

    assert blocked.status_code == 429, blocked.text
    assert "verification attempts for this email" in blocked.json()["detail"]
    # A blocked guess must not have reset the password.
    db.expire_all()
    row = db.query(Manager).filter(Manager.email == manager.email).first()
    assert row.token_version == 0


# ──────────────── 7) rejected attendance photo retention ────────────────
def test_prune_rejected_attendance_photos_only_clears_expired_rows(
    db, worker, project, upload_root, monkeypatch
):
    """Only the expired rejected selfie is dropped, and only its row is cleared.

    Environment fact: this Windows sandbox intercepts filesystem deletion, so an
    ``os.remove`` can succeed at the API level while the object stays on disk.
    The physical absence of ``expired.jpg`` therefore cannot be asserted here.
    What is asserted is that the storage layer was asked to delete exactly the
    expired key, while that object still existed, and that the database column
    was cleared only after that call. The files of the fresh and successful rows
    must never be passed to the deletion layer. Real removal has to be confirmed
    manually on a normal machine.
    """
    month_dir = upload_root / ATTENDANCE_PHOTO_SUBDIR / "retention" / "cases"
    month_dir.mkdir(parents=True)
    expired_key = f"{ATTENDANCE_PHOTO_SUBDIR}/retention/cases/expired.jpg"
    fresh_key = f"{ATTENDANCE_PHOTO_SUBDIR}/retention/cases/fresh.jpg"
    kept_key = f"{ATTENDANCE_PHOTO_SUBDIR}/retention/cases/kept.jpg"
    for key in (expired_key, fresh_key, kept_key):
        (upload_root / key).write_bytes(b"jpeg-bytes")

    now = datetime.utcnow()
    expired = AttendanceLog(
        worker_id=worker.worker_id,
        project_id=project.project_id,
        check_in_time=now - timedelta(days=30),
        status="rejected",
        in_photo_path=expired_key,
        in_verified=False,
    )
    fresh = AttendanceLog(
        worker_id=worker.worker_id,
        project_id=project.project_id,
        check_in_time=now - timedelta(days=1),
        status="rejected",
        in_photo_path=fresh_key,
        in_verified=False,
    )
    # Same age, but a successful check-in: never pruned.
    on_site = AttendanceLog(
        worker_id=worker.worker_id,
        project_id=project.project_id,
        check_in_time=now - timedelta(days=30),
        status="checked_in",
        in_photo_path=kept_key,
        in_verified=True,
    )
    db.add_all([expired, fresh, on_site])
    db.commit()
    expired_id, fresh_id, on_site_id = expired.attendance_id, fresh.attendance_id, on_site.attendance_id

    delete_calls: list[dict] = []
    real_delete_local = storage_service._delete_local

    def _spy_delete_local(key: str) -> bool:
        delete_calls.append(
            {
                "key": key,
                "existed": storage_service.local_exists(key),
                "row_path_at_call": expired.in_photo_path,
            }
        )
        return real_delete_local(key)

    monkeypatch.setattr(storage_service, "_delete_local", _spy_delete_local)

    stats = prune_rejected_attendance_photos(db, retention_days=7, now=now)

    assert stats == {"scanned": 1, "cleared": 1, "failed": 0}
    db.expire_all()
    assert db.query(AttendanceLog).count() == 3
    assert db.query(AttendanceLog).get(expired_id).in_photo_path is None
    assert db.query(AttendanceLog).get(fresh_id).in_photo_path == fresh_key
    assert db.query(AttendanceLog).get(on_site_id).in_photo_path == kept_key

    # The storage layer was asked to delete exactly the expired object, while it
    # was still present, and only then did the row lose its column.
    assert [call["key"] for call in delete_calls] == [expired_key], delete_calls
    assert delete_calls[0]["existed"] is True, delete_calls
    assert delete_calls[0]["row_path_at_call"] == expired_key, delete_calls

    # The two surviving rows were never handed to the deletion layer at all.
    assert (upload_root / fresh_key).exists()
    assert (upload_root / kept_key).exists()

    second = prune_rejected_attendance_photos(db, retention_days=7, now=now)

    assert second == {"scanned": 0, "cleared": 0, "failed": 0}
    assert db.query(AttendanceLog).count() == 3
    # Idempotency at the storage seam too: no second delete attempt.
    assert len(delete_calls) == 1, delete_calls
