from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles
from contextlib import asynccontextmanager
from sqlalchemy import text
import logging
import os
import time

from app.database import (
    engine, Base, SessionLocal, settings, validate_production_settings,
)
from app import models
from app import storage_service
from app.http_layer import install_http_layer
from app.db_migrate import (
    ensure_settings_columns, ensure_fcm_columns, ensure_attendance_columns,
    ensure_task_timestamp_columns, ensure_task_progress_columns,
    ensure_ai_decision_log_table, ensure_ai_decision_log_indexes,
    ensure_task_progress_log_audit_columns, ensure_common_task_tables,
    ensure_specialty_columns,
    ensure_inspection_schema, ensure_file_categories,
    ensure_performance_indexes, ensure_token_version_columns,
    ensure_notification_dedupe_key, ensure_manager_rename,
    ensure_required_workers_column,
    ensure_project_worker_membership, ensure_project_attendance_defaults,
)

logger = logging.getLogger("buildsmart.startup")

# Single source of truth for the version reported by ``/``, ``/health`` and the
# generated OpenAPI document (they used to disagree with each other).
API_VERSION = os.getenv("APP_VERSION", "1.28.0")
API_DESCRIPTION = (
    "BuildSmart — construction site management API (attendance, tasks, "
    "inspection, files, reporting). Every data route requires a Supabase-issued "
    "credential or a JWT obtained from /api/auth/login."
)

# Do this before the service accepts requests. A Render deployment without a
# real JWT signing key or an explicit Web origin must fail closed, not quietly
# run with the local-development defaults.
validate_production_settings()

# Database bootstrap runs at import time, i.e. BEFORE uvicorn binds the port.
# It must never abort the process: when the database is unreachable the raised
# OperationalError would kill the import, uvicorn would exit with status 1 and
# the platform (Render) would report "Deploy failed" / never pass the port
# scan. Keep the API booting instead and surface the state on /health.
DB_READY = False
DB_BOOTSTRAP_ERROR = ""
# Render provides this built-in value for Git-backed deploys.  Returning it from
# health lets CI distinguish a healthy *old* instance from the commit it just
# asked Render to deploy.
BUILD_REVISION = (
    os.getenv("RENDER_GIT_COMMIT")
    or os.getenv("GIT_COMMIT")
    or "local"
).strip()


def _bootstrap_database() -> None:
    """Create tables / run light migrations / seed settings, without crashing boot."""
    global DB_READY, DB_BOOTSTRAP_ERROR
    try:
        # Supervisor -> manager rename runs FIRST: create_all would otherwise
        # create an empty "managers" table next to the populated "supervisors"
        # one and every existing account would disappear from the API.
        renamed = ensure_manager_rename(engine)
        if renamed:
            logger.info("Supervisor->Manager migration: %s", ", ".join(renamed))
        # Keep creation and protection of the deletion queue in one database
        # transaction: Supabase exposes public tables through its data API.
        with engine.begin() as conn:
            Base.metadata.create_all(bind=conn)
            if conn.dialect.name == "postgresql":
                conn.execute(text("ALTER TABLE public.project_deletion_objects ENABLE ROW LEVEL SECURITY"))
                conn.execute(text("ALTER TABLE public.project_workers ENABLE ROW LEVEL SECURITY"))
        # Existing SQLite databases don't get new columns via create_all — patch them.
        ensure_settings_columns(engine)
        ensure_fcm_columns(engine)
        ensure_attendance_columns(engine)
        ensure_project_attendance_defaults(engine)
        ensure_task_timestamp_columns(engine)
        ensure_task_progress_columns(engine)
        ensure_required_workers_column(engine)
        ensure_project_worker_membership(engine)
        ensure_specialty_columns(engine)
        ensure_ai_decision_log_table(engine)
        # Composite (project_id, created_at, stage) index for decision-log analytics.
        ensure_ai_decision_log_indexes(engine)
        # Reopen audit columns (who / when / from -> to / why).
        ensure_task_progress_log_audit_columns(engine)
        # Daily common tasks + toolbox issues (CREATE TABLE IF NOT EXISTS, so an
        # existing database gains the two tables without touching its rows).
        ensure_common_task_tables(engine)
        # Request for Inspection: worker_id column, per-worker unique indexes and
        # the foreman roster table (all in place, no data rewritten).
        ensure_inspection_schema(engine)
        # Files: fold the legacy file_category values into the four folders.
        ensure_file_categories(engine)
        # Auth: JWT revocation counter on both account tables (additive, default 0).
        ensure_token_version_columns(engine)
        # Notifications: dedupe key + unique index, so a concurrent overdue sweep
        # cannot push the same notification twice.
        ensure_notification_dedupe_key(engine)
        # Read-path composite indexes for the list endpoints (create-only, no
        # row or column is touched). Logged so a slow boot is explicable.
        added_indexes = ensure_performance_indexes(engine)
        if added_indexes:
            logger.info("Created %d performance index(es): %s", len(added_indexes), ", ".join(added_indexes))
        # Ensure the single-row settings table exists with default values on startup.
        with SessionLocal() as db:
            if db.query(models.Settings).count() == 0:
                db.add(models.Settings(id=1))
                db.commit()
        DB_READY = True
        DB_BOOTSTRAP_ERROR = ""
        logger.info("Database bootstrap completed.")
    except Exception as exc:  # startup must not crash the whole service
        DB_READY = False
        DB_BOOTSTRAP_ERROR = f"{type(exc).__name__}: {exc}".splitlines()[0]
        logger.error(
            "Database bootstrap FAILED - the API will boot but data endpoints "
            "cannot work. Check that DATABASE_URL points to a reachable, "
            "existing database. Cause: %s", DB_BOOTSTRAP_ERROR,
        )


_bootstrap_database()

# Semantic-model self-check. The joblib artefacts are scikit-learn pickles, and a
# version skew used to be swallowed at request time (silent fallback to keyword
# rules). Loading them once at boot turns "the classifier never actually ran" into
# an explicit startup log line, and /health keeps reporting the outcome.
try:
    from app import ai_service as _ai_service
    _ai_service.log_model_status()
except Exception as _exc:  # never block boot on the model check
    logger.error(
        "Semantic model self-check FAILED: %s",
        f"{type(_exc).__name__}: {_exc}".splitlines()[0],
    )

def _start_background_sweeper() -> None:
    """Kick off the time-driven notification sweep (task overdue).
    Disable with ENABLE_NOTIFY_SCHEDULER=0."""
    try:
        from app.scheduler import start_scheduler

        start_scheduler()
    except Exception as exc:  # never block boot on the sweeper
        logger.error(
            "notification scheduler failed to start: %s",
            f"{type(exc).__name__}: {exc}".splitlines()[0],
        )


def _stop_background_sweeper() -> None:
    try:
        from app.scheduler import stop_scheduler

        stop_scheduler()
    except Exception:
        logger.exception("notification scheduler failed to stop cleanly")


@asynccontextmanager
async def lifespan(_app: FastAPI):
    """Own the startup/shutdown work (replaces the deprecated ``on_event`` hooks).

    The database bootstrap deliberately stays at import time: it must run before
    uvicorn binds the port so an unreachable database is reported on /health
    instead of failing the platform's port scan.
    """
    _start_background_sweeper()
    from app import project_cleanup_scheduler
    project_cleanup_scheduler.start()
    try:
        yield
    finally:
        project_cleanup_scheduler.stop()
        _stop_background_sweeper()


app = FastAPI(
    title="BuildSmart Construction Management API",
    description=API_DESCRIPTION,
    version=API_VERSION,
    lifespan=lifespan,
)
# Security headers + request id + timing/error handling for every route.
install_http_layer(app)
# CORS is limited to the methods and headers this API actually serves. The old
# ``["*"]`` pair combined with ``allow_credentials=True`` was the pattern that
# makes a copy-paste misconfiguration dangerous, so the defaults here are the
# explicit list rather than a wildcard.
_CORS_METHODS = ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]
_CORS_HEADERS = [
    "Authorization",
    "Content-Type",
    "Accept",
    "Origin",
    "X-Requested-With",
    "X-Request-ID",
]
app.add_middleware(
    CORSMiddleware, allow_origins=settings.cors_origins, allow_credentials=True,
    allow_methods=_CORS_METHODS, allow_headers=_CORS_HEADERS,
)

# ✅ Mount backend static HTML → accessible at /html/index.html
_STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "static_html")
os.makedirs(_STATIC, exist_ok=True)
app.mount("/html", StaticFiles(directory=_STATIC, html=True), name="static_html")


def _database_latency_ms() -> float | None:
    """Round-trip time of a trivial query, so a degrading database is visible."""
    started = time.perf_counter()
    try:
        with engine.connect() as conn:
            conn.execute(text("SELECT 1"))
    except Exception:
        return None
    return round((time.perf_counter() - started) * 1000, 1)


@app.get("/", tags=["🏠 System"], summary="Service banner")
def root():
    return {
        "status": "✅ BuildSmart API is running",
        "version": API_VERSION,
        "docs": "/docs",
    }

@app.get("/health", tags=["🏠 System"], summary="Liveness and readiness probe")
def health():
    # Expose the semantic-model state: a silently degraded classifier (missing or
    # version-skewed artefact) is otherwise indistinguishable from a healthy API.
    try:
        models = _ai_service.model_status()
    except Exception as exc:  # health must still answer
        models = {"all_loaded": False, "error": f"{type(exc).__name__}: {exc}"}
    # Photo storage is reported too: when the Supabase variables are missing the
    # upload path silently falls back to local disk, and without this field that
    # degradation is invisible from the outside.
    storage = storage_service.status()
    payload = {
        "status": "ok",
        "version": API_VERSION,
        "revision": BUILD_REVISION,
        "database": "ok" if DB_READY else "unavailable",
        "database_error": DB_BOOTSTRAP_ERROR or None,
        "database_latency_ms": _database_latency_ms() if DB_READY else None,
        "models": models,
        "models_ok": bool(models.get("all_loaded"))
        and not models.get("version_mismatch"),
        "photo_storage": storage,
    }
    # A 200 here is Render's readiness signal. Returning 503 makes a database
    # outage visible to the health checker rather than deploying an API that
    # cannot serve its data routes.
    if not DB_READY:
        return JSONResponse(status_code=503, content=payload)
    return payload

# ✅ Register routers
from app.routers.auth import router as ar;       app.include_router(ar, prefix="/api")
from app.routers.projects import router as pr;   app.include_router(pr, prefix="/api")
from app.routers.attendance import router as atr;app.include_router(atr, prefix="/api")
from app.routers.ai_task import router as air;   app.include_router(air, prefix="/api")
from app.routers.workers import router as wr;    app.include_router(wr, prefix="/api")
from app.routers.settings_router import router as ser; app.include_router(ser, prefix="/api")
from app.routers.files import router as fr; app.include_router(fr, prefix="/api")
from app.routers.ai import router as ai_r; app.include_router(ai_r, prefix="/api")
from app.routers.notifications import router as notif_r; app.include_router(notif_r, prefix="/api")
from app.routers.common_task import router as ctr, toolbox_router as tbr
app.include_router(ctr, prefix="/api"); app.include_router(tbr, prefix="/api")
from app.routers.inspection import router as insr; app.include_router(insr, prefix="/api")
