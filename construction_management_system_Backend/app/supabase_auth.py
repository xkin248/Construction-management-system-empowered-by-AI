"""Small server-side adapter for Supabase Auth email OTPs.

BuildSmart continues to own its worker/supervisor records and application JWTs.
Supabase Auth is used only as the email-code authority, so neither Supabase
session tokens nor its project keys are ever returned to the Flutter client.
"""

from __future__ import annotations

import json
import logging
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

from fastapi import HTTPException, status

from app.database import settings


logger = logging.getLogger(__name__)


def _api_key() -> str:
    """Return the safe publishable key, with a legacy server-key fallback.

    Existing Render deployments already hold both values for Supabase Storage.
    The fallback keeps old deployments working, but the publishable key is the
    intended key for the public Auth OTP endpoints.
    """

    return settings.SUPABASE_PUBLISHABLE_KEY or settings.SUPABASE_SECRET_KEY


def _configuration_error() -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
        detail="Supabase email verification is not configured. Please contact support.",
    )


def _supabase_post(path: str, payload: dict[str, Any]) -> dict[str, Any]:
    """POST to Supabase Auth and turn provider errors into safe API errors."""

    base_url = settings.SUPABASE_URL.rstrip("/")
    api_key = _api_key()
    if not base_url or not api_key:
        raise _configuration_error()

    request = Request(
        f"{base_url}{path}",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "apikey": api_key,
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urlopen(request, timeout=10) as response:
            raw = response.read().decode("utf-8")
            return json.loads(raw) if raw else {}
    except HTTPError as exc:
        # Supabase's email cooldown/rate limits are authoritative. Preserve
        # 429 so the client can tell the user to wait, but never return the
        # provider's internal response (which can aid account enumeration).
        logger.warning("Supabase Auth request failed with HTTP %s", exc.code)
        if exc.code == status.HTTP_429_TOO_MANY_REQUESTS:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="Please wait before requesting another verification code.",
            ) from exc
        if 400 <= exc.code < 500:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Unable to verify the email code. Request a new code and try again.",
            ) from exc
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Email verification is temporarily unavailable. Please try again later.",
        ) from exc
    except (URLError, TimeoutError, ValueError) as exc:
        logger.warning("Supabase Auth request could not be completed: %s", type(exc).__name__)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Email verification is temporarily unavailable. Please try again later.",
        ) from exc


def send_supabase_email_otp(*, email: str, create_user: bool) -> None:
    """Ask Supabase Auth to send its configured six-digit email OTP.

    ``create_user`` is true for a public registration and for legacy local
    accounts during password reset. It lets Supabase establish the matching
    Auth identity without a database migration or a separate admin password.
    """

    _supabase_post(
        "/auth/v1/otp",
        {"email": email, "create_user": create_user},
    )


def verify_supabase_email_otp(*, email: str, code: str) -> None:
    """Consume a Supabase-issued code, accepting only proof for this email."""

    response = _supabase_post(
        "/auth/v1/verify",
        {"email": email, "token": code, "type": "email"},
    )
    verified_email = ((response.get("user") or {}).get("email") or "").strip().lower()
    if verified_email != email:
        # A successful Supabase response must correspond to the address that
        # initiated this action. Do not accept a session for another account.
        logger.warning("Supabase Auth returned a mismatched verified email")
        raise HTTPException(400, "Invalid verification code")
