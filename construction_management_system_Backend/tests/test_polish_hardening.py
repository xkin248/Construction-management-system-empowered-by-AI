"""Tests for the backend hardening pass.

Covers the four things that were added without any feature change:
* the in-process rate limiter (window, retry hint, clear, disabled switch),
* the HTTP layer (request id, security headers, JSON 500 with a request id),
* session hygiene in ``get_db`` (rollback before close on failure),
* the idempotent performance indexes created at boot.

Every test runs against in-memory SQLite or a local ``FastAPI`` app; the
production engine is never touched.
"""

import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from app import database, rate_limit
from app.db_migrate import ensure_performance_indexes
from app.http_layer import install_http_layer
from app.rate_limit import SlidingWindowLimiter


@pytest.fixture(autouse=True)
def _clean_limits():
    """Every test starts from empty windows and an enabled limiter."""
    rate_limit.reset_all()
    yield
    rate_limit.reset_all()


# ────────────────── rate limiter ──────────────────

def test_limiter_allows_limit_then_blocks():
    limiter = SlidingWindowLimiter("unit", limit=3, window_seconds=60)

    for _ in range(3):
        assert limiter.consume("k") is None

    assert limiter.current("k") == 3
    # A full bucket is already reported as blocking, which is what a caller that
    # only *checks* (login: count failures, check before verifying) needs.
    assert limiter.retry_after("k") is not None

    blocked_for = limiter.consume("k")
    assert blocked_for is not None and blocked_for >= 1
    assert limiter.current("k") >= 4


def test_limiter_isolates_keys_and_clears():
    limiter = SlidingWindowLimiter("unit", limit=1, window_seconds=60)
    assert limiter.consume("a") is None
    assert limiter.consume("b") is None          # other key unaffected
    assert limiter.consume("a") is not None

    limiter.clear("a")
    assert limiter.consume("a") is None          # cleared bucket starts over


def test_limiter_expires_old_hits():
    limiter = SlidingWindowLimiter("unit", limit=1, window_seconds=1)
    assert limiter.consume("k") is None
    assert limiter.consume("k") is not None

    # Simulate the window elapsing without sleeping in the test.
    limiter._hits["k"] = [stamp - 2 for stamp in limiter._hits["k"]]
    assert limiter.consume("k") is None


def test_check_does_not_consume_but_enforce_does():
    limiter = SlidingWindowLimiter("unit", limit=2, window_seconds=60)

    rate_limit.check(limiter, "k")               # no hit recorded
    assert limiter.current("k") == 0

    rate_limit.enforce(limiter, "k")
    rate_limit.enforce(limiter, "k")
    assert limiter.current("k") == 2

    with pytest.raises(HTTPException) as blocked:
        rate_limit.check(limiter, "k")
    assert blocked.value.status_code == 429
    assert "Retry-After" in (blocked.value.headers or {})


def test_enforce_raises_429_with_retry_after():
    limiter = SlidingWindowLimiter("unit", limit=1, window_seconds=60)
    rate_limit.enforce(limiter, "k")
    with pytest.raises(HTTPException) as blocked:
        rate_limit.enforce(limiter, "k")
    assert blocked.value.status_code == 429
    assert int(blocked.value.headers["Retry-After"]) >= 1


def test_rate_limiting_can_be_disabled(monkeypatch):
    monkeypatch.setenv("RATE_LIMIT_ENABLED", "0")
    limiter = SlidingWindowLimiter("unit", limit=1, window_seconds=60)

    for _ in range(5):
        rate_limit.enforce(limiter, "k")         # never raises while disabled
    assert limiter.current("k") == 0


def test_client_ip_prefers_real_ip_header():
    class _FakeRequest:
        def __init__(self, headers, host="10.0.0.1"):
            self.headers = headers
            self.client = type("C", (), {"host": host})()

    assert rate_limit.client_ip(_FakeRequest({"x-real-ip": "1.2.3.4"})) == "1.2.3.4"
    assert rate_limit.client_ip(
        _FakeRequest({"x-forwarded-for": "5.6.7.8, 9.9.9.9"})
    ) == "5.6.7.8"
    assert rate_limit.client_ip(_FakeRequest({})) == "10.0.0.1"
    assert rate_limit.client_ip(None) == "unknown"


# ────────────────── endpoint-level throttling ──────────────────

def test_registration_otp_endpoint_is_rate_limited(engine, session_factory, monkeypatch):
    """The wiring matters as much as the limiter: prove the endpoint returns 429
    and stops sending mail once an address hits its window."""
    from app.database import get_db
    from app.routers import auth as auth_module

    sent = []
    monkeypatch.setattr(
        auth_module, "send_supabase_email_otp",
        lambda *, email, create_user: sent.append(email),
    )

    app = FastAPI()
    app.include_router(auth_module.router, prefix="/api")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    client = TestClient(app)

    limit = rate_limit.otp_request_email.limit
    endpoint = "/api/auth/otp/registration/request"
    for _ in range(limit):
        allowed = client.post(endpoint, json={"email": "throttle@example.com"})
        assert allowed.status_code == 202, allowed.text

    blocked = client.post(endpoint, json={"email": "throttle@example.com"})
    assert blocked.status_code == 429
    assert int(blocked.headers["Retry-After"]) >= 1
    # The rejected call must not have triggered another Supabase email.
    assert len(sent) == limit


# ────────────────── HTTP layer ──────────────────

def _hardened_client() -> TestClient:
    app = FastAPI()

    @app.get("/ok")
    def ok():
        return {"ok": True}

    @app.get("/boom")
    def boom():
        raise RuntimeError("kaboom")

    install_http_layer(app)
    return TestClient(app, raise_server_exceptions=False)


def test_security_headers_and_request_id_are_present():
    response = _hardened_client().get("/ok")

    assert response.status_code == 200
    assert response.headers["X-Content-Type-Options"] == "nosniff"
    assert response.headers["X-Frame-Options"] == "DENY"
    assert response.headers["Referrer-Policy"] == "no-referrer"
    assert response.headers["X-Request-ID"]
    assert response.headers["X-Response-Time-ms"].isdigit()
    # HSTS is only meaningful over HTTPS, and this client talks plain HTTP.
    assert "Strict-Transport-Security" not in response.headers


def test_incoming_request_id_is_echoed_but_sanitised():
    response = _hardened_client().get(
        "/ok", headers={"X-Request-ID": "abc-123"}
    )
    assert response.headers["X-Request-ID"] == "abc-123"

    hostile = _hardened_client().get(
        "/ok", headers={"X-Request-ID": "bad\nid with spaces"}
    )
    assert "\n" not in hostile.headers["X-Request-ID"]
    assert " " not in hostile.headers["X-Request-ID"]


def test_unhandled_error_is_json_with_request_id():
    response = _hardened_client().get("/boom", headers={"X-Request-ID": "trace-me"})

    assert response.status_code == 500
    assert response.json()["detail"] == "Internal server error"
    assert response.json()["request_id"] == "trace-me"
    assert response.headers["X-Request-ID"] == "trace-me"


# ────────────────── session hygiene ──────────────────

class _RecordingSession:
    def __init__(self):
        self.rolled_back = False
        self.closed = False

    def rollback(self):
        self.rolled_back = True

    def close(self):
        self.closed = True


def test_get_db_rolls_back_when_the_request_fails(monkeypatch):
    session = _RecordingSession()
    monkeypatch.setattr(database, "SessionLocal", lambda: session)

    generator = database.get_db()
    assert next(generator) is session
    with pytest.raises(RuntimeError):
        generator.throw(RuntimeError("boom"))

    assert session.rolled_back, "a failed request must not return a dirty session to the pool"
    assert session.closed


def test_get_db_closes_without_rollback_on_success(monkeypatch):
    session = _RecordingSession()
    monkeypatch.setattr(database, "SessionLocal", lambda: session)

    generator = database.get_db()
    assert next(generator) is session
    with pytest.raises(StopIteration):
        next(generator)

    assert not session.rolled_back
    assert session.closed


# ────────────────── performance indexes ──────────────────

def test_performance_indexes_are_created_once(engine):
    first = ensure_performance_indexes(engine)
    second = ensure_performance_indexes(engine)

    assert len(first) == 14, f"expected all 14 indexes to be created, got {first}"
    assert second == [], "a second boot must not create anything"


def test_performance_indexes_cover_the_list_endpoints(engine):
    ensure_performance_indexes(engine)
    names = set()
    with engine.connect() as conn:
        from sqlalchemy import text

        rows = conn.execute(text("SELECT name FROM sqlite_master WHERE type='index'"))
        names = {row[0] for row in rows}

    for expected in (
        "ix_files_project_category",
        "ix_files_project_created",
        "ix_tasks_project_status",
        "ix_attendance_logs_worker_check_in",
        "ix_notifications_supervisor_unread",
    ):
        assert expected in names


def test_performance_indexes_skip_unknown_tables():
    from sqlalchemy import create_engine

    empty = create_engine("sqlite://")
    try:
        assert ensure_performance_indexes(empty) == []
    finally:
        empty.dispose()
