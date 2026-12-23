from sqlalchemy import create_engine
from sqlalchemy.ext.declarative import declarative_base
from sqlalchemy.orm import sessionmaker
from pydantic_settings import BaseSettings
from dotenv import load_dotenv
import os

try: load_dotenv()
except Exception: pass

_DEFAULT_DEV_SECRET = "fyp-construction-2026-final-key"

class Settings(BaseSettings):
    DATABASE_URL: str = os.getenv("DATABASE_URL", "sqlite:///./construction_management.db")
    # The fallback is retained only for local development and tests. Production
    # startup rejects it through validate_production_settings below.
    SECRET_KEY: str = os.getenv("SECRET_KEY", _DEFAULT_DEV_SECRET)
    APP_ENV: str = os.getenv("APP_ENV", "development")
    # Comma-separated browser origins. Native Flutter requests do not send an
    # Origin header, while Web builds must be explicitly allow-listed.
    # Default to the deployed web origin instead of "*" so that copying this
    # module's defaults into a fresh deployment cannot silently enable a
    # wildcard CORS policy with credentials (validate_production_settings still
    # rejects "*" in production as a second line of defence).
    CORS_ALLOWED_ORIGINS: str = os.getenv(
        "CORS_ALLOWED_ORIGINS",
        "https://construction-management-system-empowered.onrender.com",
    )
    ALGORITHM: str = os.getenv("ALGORITHM", "HS256")
    # 12 hours instead of the old 7 days. A token that lives a week cannot be
    # recalled once a phone is lost, because the JWT is validated offline; the
    # short lifetime bounds the exposure and ``token_version`` (models) closes it
    # immediately on password reset or worker removal.
    ACCESS_TOKEN_EXPIRE_MINUTES: int = int(
        os.getenv("ACCESS_TOKEN_EXPIRE_MINUTES", "720")
    )
    # Supabase Auth is the authority that sends and verifies email OTPs. The
    # publishable key is preferred for its public Auth endpoints; the existing
    # server-only secret is retained as a deployment-compatibility fallback.
    SUPABASE_URL: str = os.getenv("SUPABASE_URL", "")
    SUPABASE_PUBLISHABLE_KEY: str = os.getenv("SUPABASE_PUBLISHABLE_KEY", "")
    SUPABASE_SECRET_KEY: str = os.getenv("SUPABASE_SECRET_KEY", "")
    # This value documents the expiry configured in Supabase Dashboard; it does
    # not control Supabase itself. Its default matches Supabase's one-hour OTP.
    SUPABASE_OTP_EXPIRES_IN_SECONDS: int = int(
        os.getenv("SUPABASE_OTP_EXPIRES_IN_SECONDS", "3600")
    )
    # GPS geofence rules
    FENCE_LEAVE_TOLERANCE_MIN: int = 10  # Auto-cancel check-in if outside the fence for more than 10 minutes
    HEARTBEAT_INTERVAL_MIN: int = 15     # Frontend location report interval
    # Attendance anti-fraud. A fix wider than this radius is not evidence of
    # presence, and a selfie whose capture time is older than the window is a
    # replayed gallery photo rather than proof of the current site visit.
    ATTENDANCE_MAX_GPS_ACCURACY_M: int = int(
        os.getenv("ATTENDANCE_MAX_GPS_ACCURACY_M", "50")
    )
    ATTENDANCE_PHOTO_MAX_AGE_MIN: int = int(
        os.getenv("ATTENDANCE_PHOTO_MAX_AGE_MIN", "10")
    )
    # Rejected check-ins keep their selfie as a record of the attempt, but only
    # for this long; the daily sweep then deletes the stored object so repeated
    # failed attempts cannot fill the bucket.
    REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS: int = int(
        os.getenv("REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS", "7")
    )
    class Config: env_file = ".env"; extra = "ignore"

    @property
    def is_production(self) -> bool:
        return self.APP_ENV.strip().lower() in {"production", "prod"}

    @property
    def cors_origins(self) -> list[str]:
        return [
            origin.strip().rstrip("/")
            for origin in self.CORS_ALLOWED_ORIGINS.split(",")
            if origin.strip()
        ]

settings = Settings()


def validate_production_settings(config: Settings = settings) -> None:
    """Fail closed when a production process would use unsafe auth/CORS values."""
    if not config.is_production:
        return

    problems = []
    if config.SECRET_KEY == _DEFAULT_DEV_SECRET or len(config.SECRET_KEY) < 32:
        problems.append("SECRET_KEY must be a unique value of at least 32 characters")
    if not config.cors_origins or "*" in config.cors_origins:
        problems.append("CORS_ALLOWED_ORIGINS must list one or more explicit HTTPS origins")
    if problems:
        raise RuntimeError("Invalid production configuration: " + "; ".join(problems))

if settings.DATABASE_URL.startswith("sqlite"):
    connect_args = {"check_same_thread": False}
else:
    # Fail fast when the DB is unreachable so the app doesn't hang during startup
    # (Render kills the deploy after the port-scan timeout when uvicorn never binds).
    connect_args = {"connect_timeout": 10}
engine = create_engine(settings.DATABASE_URL, connect_args=connect_args, pool_pre_ping=True)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)
Base = declarative_base()

def get_db():
    db = SessionLocal()
    try:
        yield db
    except Exception:
        # An exception raised inside a request leaves an open transaction on the
        # session. Returning it to the pool without a rollback would hand that
        # dirty session (and the locks it holds) to the next request that borrows
        # the same connection, so the rollback happens before the close.
        db.rollback()
        raise
    finally:
        db.close()
