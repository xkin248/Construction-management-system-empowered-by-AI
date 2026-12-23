"""In-process rate limiting for the public authentication endpoints.

The API runs as a single free-tier instance, so a process-local sliding window is
sufficient and costs nothing (Redis or SlowAPI would require an external, paid
service). Two different policies are needed:

* Login only counts *failed* attempts, per client IP and per email, so a
  legitimate user who signs in normally is never throttled while a password
  guessing loop is stopped.
* OTP request / password reset / registration count *every* call, because those
  endpoints make Supabase send an email and can otherwise be used to flood a
  mailbox.

Every threshold is read from the environment, so a test run or a staging
instance can loosen them without a code change. ``RATE_LIMIT_ENABLED=0`` turns
the whole layer off (used by the test suite, which drives the same endpoints
repeatedly from one client address).

IMPORTANT — single-worker only: the counters above are per-process in-memory
state, so they are accurate only while the API runs as a single worker process.
With multiple workers (uvicorn ``--workers N`` or ``WEB_CONCURRENCY=N``) every
worker keeps its own independent copy of the sliding windows, so each configured
limit is effectively multiplied by the number of workers: a client gets roughly
``limit × workers`` attempts instead of ``limit``. A shared storage backend for
these counters (database or Redis) is NOT implemented yet — the free-tier
deployment avoids the extra dependency and runs a single worker instead.
``warn_if_multi_worker()`` logs a warning at import time when a multi-worker
start is detected; until shared storage exists, always run one worker.
"""

import logging
import os
import sys
import threading
import time
from typing import Optional

from fastapi import HTTPException, Request

logger = logging.getLogger(__name__)


def _int_env(name: str, default: int) -> int:
    raw = os.getenv(name)
    if raw is None or str(raw).strip() == "":
        return default
    try:
        return int(str(raw).strip())
    except (TypeError, ValueError):
        return default


def _enabled() -> bool:
    return str(os.getenv("RATE_LIMIT_ENABLED", "1")).strip().lower() not in {
        "0", "false", "off", "no",
    }


_MULTI_WORKER_WARNED = False


def _workers_from_env() -> int:
    """Worker count from ``WEB_CONCURRENCY`` (1 when unset or unparsable)."""
    try:
        raw = os.getenv("WEB_CONCURRENCY")
        if raw is None or str(raw).strip() == "":
            return 1
        return max(1, int(str(raw).strip()))
    except Exception:
        return 1


def _workers_from_argv(argv) -> int:
    """Largest ``--workers`` / ``-w`` value found in ``argv`` (1 when absent)."""
    try:
        items = list(argv or [])
    except Exception:
        return 1
    best = 1
    index = 0
    while index < len(items):
        try:
            token = str(items[index])
        except Exception:
            index += 1
            continue
        value = None
        if token in ("--workers", "-w"):
            if index + 1 < len(items):
                value = items[index + 1]
                index += 1
        elif token.startswith("--workers="):
            value = token.split("=", 1)[1]
        if value is not None:
            try:
                best = max(best, int(str(value).strip()))
            except Exception:
                pass
        index += 1
    return best


def warn_if_multi_worker() -> int:
    """Warn once when the process was started with more than one worker.

    The limiter state in this module is per process, so N workers multiply every
    configured limit by N. This probe inspects ``WEB_CONCURRENCY`` and the
    ``--workers`` flag in ``sys.argv`` (larger value wins) and reports the
    detected worker count. It is idempotent (the warning is emitted at most once
    per process) and never raises: any parsing problem degrades to ``1``.
    """
    global _MULTI_WORKER_WARNED
    try:
        workers = max(_workers_from_env(), _workers_from_argv(sys.argv))
        if workers > 1 and not _MULTI_WORKER_WARNED:
            _MULTI_WORKER_WARNED = True
            logging.getLogger("buildsmart.rate_limit").warning(
                "Rate limiting is running with %s worker processes: the in-memory "
                "counters are not shared, so every limit is effectively multiplied "
                "by %s (a client gets about limit x %s attempts). Run a single "
                "worker (uvicorn --workers 1) until the counters are moved to "
                "shared storage (database or Redis).",
                workers, workers, workers,
            )
        return workers
    except Exception:  # pragma: no cover - defensive, must never break startup
        return 1


class SlidingWindowLimiter:
    """Count attempts per key inside a fixed time window.

    ``consume`` records one attempt and returns ``None`` while the number of
    attempts stays within ``limit``; once exceeded it returns the number of
    seconds the caller should wait. Expired keys are pruned during normal use so
    an attacker cycling through addresses cannot grow the dict without bound.
    """

    def __init__(self, name: str, limit: int, window_seconds: int):
        self.name = name
        self.limit = max(1, int(limit))
        self.window_seconds = max(1, int(window_seconds))
        self._hits: dict[str, list[float]] = {}
        self._lock = threading.Lock()
        self._last_prune = time.monotonic()

    def _prune_locked(self, now: float) -> None:
        # Only scan occasionally: pruning on every call would be O(keys) per hit.
        if now - self._last_prune < self.window_seconds:
            return
        cutoff = now - self.window_seconds
        stale = [key for key, hits in self._hits.items() if not hits or hits[-1] < cutoff]
        for key in stale:
            self._hits.pop(key, None)
        self._last_prune = now

    def consume(self, key: str) -> Optional[int]:
        """Record an attempt. Returns ``None`` when allowed, else retry seconds."""
        if not key:
            return None
        now = time.monotonic()
        cutoff = now - self.window_seconds
        with self._lock:
            self._prune_locked(now)
            hits = self._hits.setdefault(key, [])
            # Drop timestamps that fell out of the window.
            if hits and hits[0] < cutoff:
                hits[:] = [stamp for stamp in hits if stamp >= cutoff]
            hits.append(now)
            if len(hits) <= self.limit:
                return None
            retry_after = int(self.window_seconds - (now - hits[0])) + 1
            return max(1, retry_after)

    def retry_after(self, key: str) -> Optional[int]:
        """Seconds to wait when ``key`` already reached its limit, else ``None``."""
        if not key:
            return None
        now = time.monotonic()
        cutoff = now - self.window_seconds
        with self._lock:
            hits = [stamp for stamp in (self._hits.get(key) or []) if stamp >= cutoff]
            if len(hits) < self.limit:
                return None
            return max(1, int(self.window_seconds - (now - hits[0])) + 1)

    def clear(self, key: str) -> None:
        if not key:
            return
        with self._lock:
            self._hits.pop(key, None)

    def reset(self) -> None:
        """Drop all state. Used by tests that exercise the limiter directly."""
        with self._lock:
            self._hits.clear()
            self._last_prune = time.monotonic()

    def current(self, key: str) -> int:
        now = time.monotonic()
        cutoff = now - self.window_seconds
        with self._lock:
            hits = self._hits.get(key) or []
            return len([stamp for stamp in hits if stamp >= cutoff])


# ────────────────── Shared limiter instances ──────────────────
# Failed sign-ins. Both counters must stay under their limit, so one noisy IP
# sharing a NAT cannot lock out a different user's email.
login_failure_ip = SlidingWindowLimiter(
    "login_ip", _int_env("LOGIN_FAIL_LIMIT_PER_IP", 15),
    _int_env("LOGIN_FAIL_WINDOW_SECONDS", 300),
)
login_failure_email = SlidingWindowLimiter(
    "login_email", _int_env("LOGIN_FAIL_LIMIT_PER_EMAIL", 8),
    _int_env("LOGIN_FAIL_WINDOW_SECONDS", 300),
)
# Outbound email triggers (Supabase OTP delivery).
otp_request_email = SlidingWindowLimiter(
    "otp_email", _int_env("OTP_REQUEST_LIMIT_PER_EMAIL", 5),
    _int_env("OTP_REQUEST_WINDOW_SECONDS", 900),
)
otp_request_ip = SlidingWindowLimiter(
    "otp_ip", _int_env("OTP_REQUEST_LIMIT_PER_IP", 20),
    _int_env("OTP_REQUEST_WINDOW_SECONDS", 900),
)
password_reset_ip = SlidingWindowLimiter(
    "password_reset_ip", _int_env("PASSWORD_RESET_LIMIT_PER_IP", 10),
    _int_env("PASSWORD_RESET_WINDOW_SECONDS", 900),
)
# OTP verification for a password reset: a six-digit code must not be guessable
# by replaying the endpoint, so attempts are capped per email.
password_reset_verify_email = SlidingWindowLimiter(
    "password_reset_verify", _int_env("PASSWORD_RESET_VERIFY_LIMIT_PER_EMAIL", 10),
    _int_env("PASSWORD_RESET_VERIFY_WINDOW_SECONDS", 900),
)
registration_ip = SlidingWindowLimiter(
    "registration_ip", _int_env("REGISTRATION_LIMIT_PER_IP", 10),
    _int_env("REGISTRATION_WINDOW_SECONDS", 3600),
)

ALL_LIMITERS = (
    login_failure_ip, login_failure_email, otp_request_email,
    otp_request_ip, password_reset_ip, password_reset_verify_email,
    registration_ip,
)


def client_ip(request: Optional[Request]) -> str:
    """Best-effort client address behind the Render proxy.

    ``X-Real-IP`` is set by Render itself and cannot be forged past it, so it is
    preferred. ``X-Forwarded-For`` is only a fallback: its first hop is
    client-supplied and therefore spoofable, which is acceptable here because a
    spoofed value only moves the rate-limit bucket, not the authenticated scope.
    """
    if request is None:
        return "unknown"
    real_ip = (request.headers.get("x-real-ip") or "").strip()
    if real_ip:
        return real_ip
    forwarded = request.headers.get("x-forwarded-for") or ""
    if forwarded.strip():
        return forwarded.split(",")[0].strip()
    return request.client.host if request.client else "unknown"


def _raise_429(limiter: SlidingWindowLimiter, key: str, retry_after: int, detail: str) -> None:
    logger.warning(
        "Rate limit %s exceeded for %s (limit %s per %ss)",
        limiter.name, key, limiter.limit, limiter.window_seconds,
    )
    raise HTTPException(
        status_code=429,
        detail=detail,
        headers={"Retry-After": str(retry_after)},
    )


def check(
    limiter: SlidingWindowLimiter,
    key: str,
    *,
    detail: str = "Too many attempts. Please try again later.",
) -> None:
    """Reject when ``key`` is already at its limit, without counting a new hit.

    Used where only failed attempts should be limited (login): the check happens
    before the password is verified and the failure is recorded afterwards.
    """
    if not _enabled():
        return
    retry_after = limiter.retry_after(key)
    if retry_after is not None:
        _raise_429(limiter, key, retry_after, detail)


def record(limiter: SlidingWindowLimiter, key: str) -> None:
    """Count one hit without raising (callers decide what a hit means)."""
    if not _enabled():
        return
    limiter.consume(key)


def enforce(
    limiter: SlidingWindowLimiter,
    key: str,
    *,
    detail: str = "Too many attempts. Please try again later.",
) -> None:
    """Count one hit and raise HTTP 429 when the limit is now exceeded."""
    if not _enabled():
        return
    retry_after = limiter.consume(key)
    if retry_after is None:
        return
    _raise_429(limiter, key, retry_after, detail)


def reset_all() -> None:
    """Clear every limiter. Used by tests and after a deliberate config change."""
    for limiter in ALL_LIMITERS:
        limiter.reset()


# Probe the start-up configuration once: with more than one worker the counters
# in this module are silently multiplied, which is worth a loud log line.
warn_if_multi_worker()
