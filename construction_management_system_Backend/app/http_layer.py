"""Cross-cutting HTTP behaviour: request ids, security headers, timing, errors.

Everything here is deliberately dependency-free middleware on top of Starlette,
so it applies to every route (including the static HTML mount) without touching
individual routers.
"""

import logging
import os
import time
import uuid

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from starlette.middleware.base import BaseHTTPMiddleware

logger = logging.getLogger("buildsmart.http")

REQUEST_ID_HEADER = "X-Request-ID"
# A request slower than this is logged with its method and path so a slow
# endpoint shows up in the Render log instead of staying invisible.
SLOW_REQUEST_MS = int(os.getenv("SLOW_REQUEST_MS", "1500"))
# Untrusted request ids are truncated and restricted to characters that are safe
# in a log line, so a client cannot inject newlines or forge a second entry.
_MAX_REQUEST_ID = 64
_SAFE_REQUEST_ID_CHARS = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")


def _clean_request_id(raw: str) -> str:
    value = "".join(ch for ch in (raw or "") if ch in _SAFE_REQUEST_ID_CHARS)
    return value[:_MAX_REQUEST_ID]


class RequestContextMiddleware(BaseHTTPMiddleware):
    """Attach a request id, measure the duration and log slow responses.

    The id is echoed in ``X-Request-ID`` so a client-visible error can be matched
    to the server log line that explains it.
    """

    async def dispatch(self, request: Request, call_next):
        request_id = _clean_request_id(request.headers.get(REQUEST_ID_HEADER, "")) or uuid.uuid4().hex[:16]
        request.state.request_id = request_id
        started = time.perf_counter()
        try:
            response = await call_next(request)
        except Exception:
            # The error handler owns the response body; the duration is logged
            # there as well, so only the id needs to be published here.
            request.state.request_started = started
            raise
        elapsed_ms = (time.perf_counter() - started) * 1000
        response.headers[REQUEST_ID_HEADER] = request_id
        response.headers["X-Response-Time-ms"] = f"{elapsed_ms:.0f}"
        if elapsed_ms >= SLOW_REQUEST_MS:
            logger.warning(
                "Slow request %s %s -> %s in %.0f ms [%s]",
                request.method, request.url.path, response.status_code, elapsed_ms, request_id,
            )
        return response


class SecurityHeadersMiddleware(BaseHTTPMiddleware):
    """Add the baseline browser-hardening headers to every response.

    The API serves JSON plus a small static HTML page, so a strict policy is safe:
    no framing, no MIME sniffing, no referrer leakage. HSTS is only emitted over
    HTTPS because browsers ignore it on plain HTTP and it would be misleading on
    a local run.
    """

    _STATIC_HEADERS = {
        "X-Content-Type-Options": "nosniff",
        "X-Frame-Options": "DENY",
        "Referrer-Policy": "no-referrer",
        "Permissions-Policy": "camera=(self), geolocation=(self), microphone=()",
    }

    async def dispatch(self, request: Request, call_next):
        response = await call_next(request)
        for header, value in self._STATIC_HEADERS.items():
            response.headers.setdefault(header, value)
        scheme = request.url.scheme
        forwarded_proto = (request.headers.get("x-forwarded-proto") or "").split(",")[0].strip()
        if scheme == "https" or forwarded_proto == "https":
            response.headers.setdefault(
                "Strict-Transport-Security", "max-age=31536000; includeSubDomains"
            )
        return response


def install_error_handlers(app: FastAPI) -> None:
    """Turn an unhandled exception into a JSON 500 that carries the request id.

    Without this, FastAPI returns ``Internal Server Error`` as plain text with no
    traceable reference and the traceback only exists in the platform log.
    ``HTTPException`` and validation errors keep their existing behaviour.
    """

    @app.exception_handler(Exception)
    async def _unhandled_exception_handler(request: Request, exc: Exception):
        request_id = getattr(request.state, "request_id", "-")
        started = getattr(request.state, "request_started", None)
        duration = f"{(time.perf_counter() - started) * 1000:.0f} ms" if started else "n/a"
        logger.exception(
            "Unhandled error %s %s [%s] after %s", request.method, request.url.path, request_id, duration
        )
        return JSONResponse(
            status_code=500,
            content={
                "detail": "Internal server error",
                "request_id": request_id,
            },
            headers={REQUEST_ID_HEADER: request_id},
        )


def install_http_layer(app: FastAPI) -> None:
    """Register the middleware stack in the order Starlette evaluates it.

    ``add_middleware`` prepends, so the last one added runs outermost: CORS must
    stay outermost (added by the caller after this function) for preflight and
    error responses to carry the CORS headers.
    """
    app.add_middleware(SecurityHeadersMiddleware)
    app.add_middleware(RequestContextMiddleware)
    install_error_handlers(app)
