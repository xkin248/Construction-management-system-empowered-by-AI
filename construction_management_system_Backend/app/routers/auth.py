from fastapi import APIRouter, Depends, HTTPException, Request, status
from fastapi.security import OAuth2PasswordRequestForm, OAuth2PasswordBearer
from sqlalchemy.orm import Session
from jose import jwt
from datetime import datetime, timedelta
import hmac
import hashlib
import logging
from typing import Optional

from passlib.context import CryptContext

# Account passwords must never silently fall back to a fast SHA-256 digest.
# bcrypt is pinned in requirements.txt; if it is unavailable the service should
# fail safely rather than accepting a weak new password hash.
pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto", bcrypt__rounds=12)
logger = logging.getLogger(__name__)

from app.database import get_db, settings
from app.models import Project, Manager, Worker, ProjectWorker
from app.worker_pool import worker_in_project
from app.schemas import (
    ManagerCreate, ManagerOut,
    WorkerAuthCreate, WorkerAuthOut,
    CurrentUser, OtpRequest, OtpRequestOut, PasswordReset,
)
from app.supabase_auth import send_supabase_email_otp, verify_supabase_email_otp
from app import rate_limit

router = APIRouter(prefix="/auth", tags=["🔐 Auth"])
oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/login", auto_error=False)

# ────────────────── Password Helpers ──────────────────
def hpw(r):
    return pwd_context.hash(r)


def vpw(r, h):
    try:
        # Keep verification for historical hashes only, so an account created
        # by an old build can sign in once and be upgraded below. New accounts
        # are always bcrypt hashed.
        if h.startswith("sha256$"):
            legacy = "sha256$" + hashlib.sha256(r.encode()).hexdigest()
            return hmac.compare_digest(h, legacy)
        return pwd_context.verify(r, h)
    except (AttributeError, TypeError, ValueError):
        return False


def _password_needs_upgrade(password_hash: str) -> bool:
    if not password_hash:
        return False
    if password_hash.startswith("sha256$"):
        return True
    try:
        return pwd_context.needs_update(password_hash)
    except (AttributeError, TypeError, ValueError):
        return False
def mk_tok(sub, user_type, m=None, tv=0):
    """Mint an access token, stamping the account's current revocation counter.

    ``tv`` mirrors ``token_version`` on the account row. Renaming a password or
    removing a worker increments that column, so the token carries the value it
    was issued under and ``cu`` can tell whether it has been invalidated.
    """
    exp = datetime.utcnow()+timedelta(minutes=m or settings.ACCESS_TOKEN_EXPIRE_MINUTES)
    return jwt.encode(
        {"sub": sub, "user_type": user_type, "exp": exp, "tv": int(tv or 0)},
        settings.SECRET_KEY, algorithm=settings.ALGORITHM,
    )


def _token_version(account) -> int:
    """Current ``token_version`` of a Manager/Worker row.

    Rows created before the migration report ``None`` here; treating that as 0
    keeps them usable instead of locking the account out.
    """
    try:
        return int(getattr(account, "token_version", 0) or 0)
    except (TypeError, ValueError):
        return 0


def _check_token_version(payload: dict, account) -> None:
    """Reject a token that was issued before the account was invalidated.

    A token signed by an older build carries no ``tv`` claim. It is read as 0 on
    purpose, so rolling this change out does not sign every live session out at
    once; only an explicit bump (password reset, worker removal) revokes tokens.
    """
    try:
        presented = int(payload.get("tv") or 0)
    except (TypeError, ValueError):
        presented = 0
    if presented != _token_version(account):
        raise HTTPException(401, "Your session is no longer valid. Please log in again.")


def _normalise_email(email: str) -> str:
    return email.strip().lower()


# ────────────────── Role Configuration ──────────────────
REGISTER_ALLOWED_ROLES = {"worker"}
LOGIN_ALLOWED_ROLES = {"worker", "site_manager"}

# ────────────────── Unified Current User Dependency ──────────────────
def cu(t=Depends(oauth2_scheme), db=Depends(get_db)) -> CurrentUser:
    if not t:
        raise HTTPException(401, "Please log in first")
    try:
        payload = jwt.decode(t, settings.SECRET_KEY, algorithms=[settings.ALGORITHM])
        email = payload.get("sub")
        user_type = payload.get("user_type", "manager")
    except Exception:
        raise HTTPException(401, "Login session has expired")
    if not email:
        raise HTTPException(401, "Login session has expired")

    if user_type == "worker":
        u = db.query(Worker).filter(Worker.email == email).first()
        if not u:
            raise HTTPException(401, "Worker account does not exist")
        _check_token_version(payload, u)
        if (u.role or "worker") not in LOGIN_ALLOWED_ROLES:
            raise HTTPException(403, "This role is not allowed to log in")
        return CurrentUser(
            user_type="worker",
            id=u.worker_id,
            email=u.email or "",
            name=u.name,
            role=u.role or "worker",
            phone=u.phone,
            worker_id=u.worker_id,
        )
    else:
        u = db.query(Manager).filter(Manager.email == email).first()
        if not u:
            raise HTTPException(401, "User does not exist")
        _check_token_version(payload, u)
        if (u.role or "site_manager") not in LOGIN_ALLOWED_ROLES:
            raise HTTPException(403, "This role is not allowed to log in")
        return CurrentUser(
            user_type="manager",
            id=u.manager_id,
            email=u.email,
            name=u.full_name,
            role=u.role or "site_manager",
            phone=u.phone,
            manager_id=u.manager_id,
        )

# ────────────────── Role-Based Permission Dependencies ──────────────────
def optional_current_user(
    t: Optional[str] = Depends(oauth2_scheme), db: Session = Depends(get_db)
) -> Optional[CurrentUser]:
    """Resolve a caller when a bearer token is present, otherwise stay public.

    Public worker registration must remain accessible to a new user, while an
    authenticated site manager can still create an account for a worker. An
    invalid token is never treated as anonymous.
    """
    if not t:
        return None
    return cu(t=t, db=db)


def require_worker(user: CurrentUser = Depends(cu)) -> CurrentUser:
    if user.role != "worker":
        raise HTTPException(403, "This feature is only available to Worker accounts")
    return user

def require_site_manager(user: CurrentUser = Depends(cu)) -> CurrentUser:
    if user.role != "site_manager":
        raise HTTPException(403, "This feature is only available to Site Manager accounts")
    return user

def require_any_authorized(user: CurrentUser = Depends(cu)) -> CurrentUser:
    if user.role not in LOGIN_ALLOWED_ROLES:
        raise HTTPException(403, "Unauthorized role")
    return user


def project_for_user(db: Session, user: CurrentUser, project_id: int, *, manager_only: bool = False) -> Project:
    """Return a project only when it is in the caller's permitted scope.

    Project ids are sequential and therefore must never be treated as an
    authorization boundary.  Managers are limited to projects they own;
    workers can only access their assigned project.  Callers that perform a
    management action pass ``manager_only=True``.
    """
    project = db.get(Project, project_id)
    if not project:
        raise HTTPException(404, "Project does not exist")

    if user.user_type == "manager":
        if project.manager_id != user.id:
            raise HTTPException(403, "You do not have access to this project")
        return project

    if manager_only:
        raise HTTPException(403, "This feature is only available to Site Manager accounts")

    worker = db.get(Worker, user.id)
    if not worker or not worker_in_project(db, worker, project.project_id):
        raise HTTPException(403, "You do not have access to this project")
    return project

async def get_current_user_ws(token: str, db: Session):
    try:
        payload = jwt.decode(token, settings.SECRET_KEY, algorithms=[settings.ALGORITHM])
        email = payload.get("sub")
        user_type = payload.get("user_type", "manager")
    except Exception:
        raise HTTPException(status_code=401, detail="Login session has expired")

    if user_type == "worker":
        u = db.query(Worker).filter(Worker.email == email).first()
        if not u:
            raise HTTPException(status_code=401, detail="Worker account does not exist")
        # The websocket shares the REST session: a revoked token must not keep a
        # live socket open after a password reset or a worker removal.
        _check_token_version(payload, u)
        return CurrentUser(
            user_type="worker", id=u.worker_id, email=u.email or "",
            name=u.name, role=u.role or "worker", phone=u.phone,
        )
    else:
        u = db.query(Manager).filter(Manager.email == email).first()
        if not u:
            raise HTTPException(status_code=401, detail="User does not exist")
        _check_token_version(payload, u)
        return CurrentUser(
            user_type="manager", id=u.manager_id, email=u.email,
            name=u.full_name, role=u.role or "site_manager", phone=u.phone,
        )

# ────────────────── Worker ONLY Registration ──────────────────
@router.post(
    "/otp/registration/request",
    response_model=OtpRequestOut,
    status_code=status.HTTP_202_ACCEPTED,
)
def request_registration_otp(
    d: OtpRequest, request: Request, db: Session = Depends(get_db)
):
    """Send a code needed to complete public worker registration."""
    email = _normalise_email(str(d.email))
    # Every call makes Supabase send an email, so the address and the caller's
    # address are both capped before anything is sent.
    rate_limit.check(
        rate_limit.otp_request_ip, rate_limit.client_ip(request),
        detail="Too many verification codes requested. Please try again later.",
    )
    rate_limit.enforce(
        rate_limit.otp_request_email, email,
        detail="Too many verification codes requested for this email. Please try again later.",
    )
    if db.query(Worker).filter(Worker.email == email).first() or db.query(Manager).filter(
        Manager.email == email
    ).first():
        raise HTTPException(400, "This email is already registered")
    send_supabase_email_otp(email=email, create_user=True)
    return OtpRequestOut(
        message="Verification code sent",
        expires_in_seconds=settings.SUPABASE_OTP_EXPIRES_IN_SECONDS,
    )


@router.post(
    "/otp/password-reset/request",
    response_model=OtpRequestOut,
    status_code=status.HTTP_202_ACCEPTED,
)
def request_password_reset_otp(
    d: OtpRequest, request: Request, db: Session = Depends(get_db)
):
    """Send a reset code when the email belongs to an active account.

    The response intentionally remains the same when it does not, so this
    public endpoint cannot be used to enumerate accounts.
    """
    email = _normalise_email(str(d.email))
    # Throttled like the registration OTP: the response never reveals whether the
    # account exists, so the rate limit is applied before that check.
    rate_limit.check(
        rate_limit.password_reset_ip, rate_limit.client_ip(request),
        detail="Too many reset codes requested. Please try again later.",
    )
    rate_limit.enforce(
        rate_limit.otp_request_email, email,
        detail="Too many reset codes requested for this email. Please try again later.",
    )
    account = db.query(Worker).filter(Worker.email == email).first() or db.query(
        Manager
    ).filter(Manager.email == email).first()
    if account:
        # ``create_user`` onboards an existing local-only account in Supabase
        # Auth on its first reset, without exposing whether it existed first.
        send_supabase_email_otp(email=email, create_user=True)
    return OtpRequestOut(
        message="If the email is registered, a verification code has been sent",
        expires_in_seconds=settings.SUPABASE_OTP_EXPIRES_IN_SECONDS,
    )


@router.post("/password/reset")
def reset_password(d: PasswordReset, request: Request, db: Session = Depends(get_db)):
    """Set a new password only after a valid, single-use reset OTP."""
    email = _normalise_email(str(d.email))
    # A six-digit code must not be brute-forceable: attempts are capped per caller
    # and per email before the code is handed to Supabase for verification.
    rate_limit.check(
        rate_limit.password_reset_ip, rate_limit.client_ip(request),
        detail="Too many password reset attempts. Please try again later.",
    )
    rate_limit.check(
        rate_limit.password_reset_verify_email, email,
        detail="Too many verification attempts for this email. Please try again later.",
    )
    account = db.query(Worker).filter(Worker.email == email).first() or db.query(
        Manager
    ).filter(Manager.email == email).first()
    # Keep the same error as an account with no OTP to avoid exposing whether
    # the email is registered.
    if not account:
        raise HTTPException(400, "Request a verification code first")

    # Supabase burns the code as soon as it is verified, so a correct code cannot
    # be replayed. This limit is the second gate: it bounds how many guesses the
    # same email (and the same caller) may burn while the code is still unused.
    try:
        verify_supabase_email_otp(email=email, code=d.otp_code)
    except HTTPException:
        # A rejected code is exactly what a guessing loop produces, so the failure
        # itself consumes the budget before the error leaves the API.
        rate_limit.record(rate_limit.password_reset_verify_email, email)
        rate_limit.record(rate_limit.password_reset_ip, rate_limit.client_ip(request))
        raise
    try:
        account.password_hash = hpw(d.password)
        # Tokens issued under the old password must stop working everywhere: the
        # incremented counter makes every dependency reject them with a 401.
        account.token_version = _token_version(account) + 1
        db.commit()
    except Exception:
        db.rollback()
        logger.exception("Password reset failed")
        raise HTTPException(500, "Unable to reset password. Please try again.")
    return {"message": "Password reset successfully"}


@router.post("/register/worker", response_model=WorkerAuthOut)
def register_worker(
    d: WorkerAuthCreate,
    request: Request,
    user: Optional[CurrentUser] = Depends(optional_current_user),
    db: Session = Depends(get_db),
):
    """Register a worker with a public OTP or an authenticated manager."""
    try:
        role_normalized = (d.role or "worker").strip().lower()
        if role_normalized not in REGISTER_ALLOWED_ROLES:
            raise HTTPException(
                403,
                f"Registration is only available for the 'worker' role. "
                f"Role '{role_normalized}' cannot be registered via this API.",
            )
        d.role = role_normalized

        email_lower = _normalise_email(str(d.email))
        if db.query(Worker).filter(Worker.email == email_lower).first():
            raise HTTPException(400, "This email is already registered as a worker")
        if db.query(Manager).filter(Manager.email == email_lower).first():
            raise HTTPException(400, "This email is already registered as a manager")

        manager_creating_account = bool(user and user.role == "site_manager")
        if not manager_creating_account:
            # Public registration creates an account with no invitation from a
            # signed-in user, so it is the only branch that needs throttling.
            rate_limit.enforce(
                rate_limit.registration_ip, rate_limit.client_ip(request),
                detail="Too many registration attempts. Please try again later.",
            )
            if d.project_id is not None:
                raise HTTPException(
                    400,
                    "Public registration cannot choose a project. "
                    "Ask your site manager to add you to the site.",
                )

        if not manager_creating_account:
            if not d.otp_code:
                raise HTTPException(400, "Request and enter the email verification code to register")
            # Verification draws on the same per-email budget as requesting codes:
            # Supabase burns the code on success, so this counter is the second
            # gate that keeps a six-digit registration code from being guessed.
            rate_limit.check(
                rate_limit.otp_request_email, email_lower,
                detail="Too many verification attempts for this email. Please try again later.",
            )
            try:
                verify_supabase_email_otp(email=email_lower, code=d.otp_code)
            except HTTPException:
                # Count the rejected code itself, otherwise a guessing loop would
                # never consume the address it is attacking.
                rate_limit.record(rate_limit.otp_request_email, email_lower)
                raise

        # A signed-in manager can only assign to one of their own projects.
        # Public self-registration always starts unassigned: a numeric project
        # id from the client would let anyone join another site, so the
        # manager assigns the worker later.
        project_id = d.project_id
        if manager_creating_account and project_id is not None:
            project_for_user(db, user, project_id, manager_only=True)
        if project_id is None and manager_creating_account:
            first_p = db.query(Project).filter(Project.manager_id == user.id).order_by(
                Project.project_id.asc()
            ).first()
            project_id = first_p.project_id if first_p else None
        elif not manager_creating_account:
            project_id = None

        w = Worker(
            name=d.name.strip(),
            email=email_lower,
            password_hash=hpw(d.password),
            phone=d.phone,
            ic_number=d.ic_number,
            trade=d.trade,
            specialties=d.specialties,
            project_id=project_id,
            owner_manager_id=user.id if manager_creating_account else None,
            role=d.role,
            has_safety_training=False,
            is_safety_officer=False,
        )
        db.add(w)
        db.flush()
        if project_id is not None:
            db.add(ProjectWorker(project_id=project_id, worker_id=w.worker_id))
        db.commit()
        db.refresh(w)
        return w
    except HTTPException:
        raise
    except Exception:
        db.rollback()
        logger.exception("Worker registration failed")
        raise HTTPException(500, "Unable to create worker account. Please try again.")

# ────────────────── Legacy /register endpoint ──────────────────
@router.post("/register", response_model=ManagerOut)
def reg(d: ManagerCreate, db=Depends(get_db)):
    """Legacy registration endpoint — now BLOCKED for all roles.
    Only the /auth/register/worker endpoint allows registration (worker only)."""
    role_normalized = (d.role or "site_manager").strip().lower()
    raise HTTPException(
        403,
        f"Direct registration is disabled for role '{role_normalized}'. "
        f"Registration is only available for the 'worker' role via /auth/register/worker. "
        f"Site managers must be invited by an admin.",
    )

# ────────────────── Unified Login (Worker + Site Manager) ──────────────────
@router.post("/login")
def login(request: Request, f: OAuth2PasswordRequestForm=Depends(), db=Depends(get_db)):
    """Login endpoint — ONLY allows 'worker' and 'site_manager' roles.
    Other roles are rejected. The system auto-detects the account type."""
    try:
        e = f.username.strip().lower()
        ip = rate_limit.client_ip(request)

        # Once either window is exhausted the request is rejected before any
        # password work happens, so a guessing loop stays cheap and bounded.
        rate_limit.check(
            rate_limit.login_failure_ip, ip,
            detail="Too many failed sign-in attempts. Please wait and try again.",
        )
        rate_limit.check(
            rate_limit.login_failure_email, e,
            detail="Too many failed sign-in attempts for this account. Please wait and try again.",
        )

        sup = db.query(Manager).filter(Manager.email == e).first()
        wrk = db.query(Worker).filter(Worker.email == e).first()

        user_obj = None
        user_type = None

        if sup and vpw(f.password, sup.password_hash):
            user_obj = sup
            user_type = "manager"
        elif wrk and wrk.password_hash and vpw(f.password, wrk.password_hash):
            user_obj = wrk
            user_type = "worker"

        if not user_obj:
            # Only failures count towards the limit, so a successful sign-in does
            # not consume the budget of the account or the network it came from.
            rate_limit.record(rate_limit.login_failure_ip, ip)
            rate_limit.record(rate_limit.login_failure_email, e)
            raise HTTPException(401, "Incorrect email or password")

        rate_limit.login_failure_email.clear(e)

        role = (user_obj.role or ("site_manager" if user_type == "manager" else "worker")).strip().lower()

        if role not in LOGIN_ALLOWED_ROLES:
            raise HTTPException(
                403,
                f"Role '{role}' is not allowed to log in. "
                f"Only 'worker' and 'site_manager' can access the system.",
            )

        # Upgrade weak legacy hashes (and bcrypt hashes with old work factors)
        # only after the correct password has been supplied. A failed optional
        # upgrade must not turn a valid login into an outage.
        if _password_needs_upgrade(user_obj.password_hash):
            try:
                user_obj.password_hash = hpw(f.password)
                db.commit()
            except Exception:
                db.rollback()
                logger.exception("Password hash upgrade failed for authenticated user")

        # The fresh token carries the account's current counter, so it survives
        # only until the next reset/removal bump.
        token = mk_tok(e, user_type, tv=_token_version(user_obj))

        if user_type == "manager":
            return {
                "access_token": token,
                "token_type": "bearer",
                "expires_in": settings.ACCESS_TOKEN_EXPIRE_MINUTES * 60,
                "user_type": "manager",
                "user": {
                    "manager_id": user_obj.manager_id,
                    "id": user_obj.manager_id,
                    "full_name": user_obj.full_name,
                    "name": user_obj.full_name,
                    "email": user_obj.email,
                    "phone": user_obj.phone,
                    "role": role,
                },
            }
        else:
            return {
                "access_token": token,
                "token_type": "bearer",
                "expires_in": settings.ACCESS_TOKEN_EXPIRE_MINUTES * 60,
                "user_type": "worker",
                "user": {
                    "worker_id": user_obj.worker_id,
                    "id": user_obj.worker_id,
                    "name": user_obj.name,
                    "full_name": user_obj.name,
                    "email": user_obj.email,
                    "phone": user_obj.phone,
                    "role": role,
                    "trade": user_obj.trade,
                    "specialties": user_obj.specialties or [],
                    "ic_number": user_obj.ic_number,
                    "project_id": user_obj.project_id,
                },
            }
    except HTTPException:
        raise
    except Exception:
        logger.exception("Login failed")
        raise HTTPException(500, "Unable to sign in right now. Please try again.")

# ────────────────── /me — returns profile for any authorized user ──────────────────
@router.get("/me")
def me(user: CurrentUser = Depends(cu)):
    return {
        "user_type": user.user_type,
        "id": user.id,
        "name": user.name,
        "full_name": user.name,
        "email": user.email,
        "phone": user.phone,
        "role": user.role,
        "manager_id": user.id if user.user_type == "manager" else None,
        "worker_id": user.id if user.user_type == "worker" else None,
    }
