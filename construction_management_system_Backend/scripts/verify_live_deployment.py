"""Post-deploy verification of the live deployment (headers, tracing, auth, throttle).

Why this file exists
--------------------
The first hand-rolled version of this check reported seven FAILs against a
healthy deployment, and every one of them was the harness's own bug::

    headers.get("X-Frame-Options")   # -> None, although the header is present

``http.client`` returns header names exactly as the server sent them, and
uvicorn sends them lower-cased. Comparing against a title-cased name therefore
misses every header -- including ``Retry-After`` on the 429 response. Two rules
follow, and this script exists so they are not re-learned by hand:

1. every header is read through :func:`hget`, which is case- and
   whitespace-insensitive, and
2. assertions describe the *contract* ("the sanitised id stays inside the safe
   alphabet", "the 429 carries a positive Retry-After") instead of a literal
   that happens to be true of today's implementation.

Run ``--self-test`` before believing a red run: it exercises the harness against
lower-cased, upper-cased and mixed-case header containers offline, so a broken
harness fails here instead of producing false alarms against production.

Usage::

    python scripts/verify_live_deployment.py --self-test
    python scripts/verify_live_deployment.py
    python scripts/verify_live_deployment.py --throttle --json-report out.json

``--throttle`` is opt-in because proving the 429 path burns one throwaway
mailbox's 15-minute window. Use ``@example.com`` addresses only; that is what the
default does, and a real account must never be used for this check.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timezone

DEFAULT_BASE = "https://construction-management-system-empowered.onrender.com"

# Mirrors the server-side contract in app/http_layer.py. Kept as a separate copy
# on purpose: if the deployment ever widens the alphabet, this check has to
# notice, so it must not import the implementation it is verifying.
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9._-]*$")
SAFE_ID_CHARS = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
MAX_ID_LEN = 64
INJECTION_CHARS = set("<>'\"&();[]{}%\\/`=+:,\n\r\t ")

SECURITY_HEADERS = (
    ("X-Content-Type-Options", "nosniff"),
    ("X-Frame-Options", "DENY"),
    ("Referrer-Policy", "no-referrer"),
)

ANONYMOUS_MUST_401 = (
    "/api/files",
    "/api/inspections/foremen",
    "/api/attendance/today",
    "/api/files?limit=10&offset=0",
)


@dataclass
class Result:
    name: str
    status: str
    detail: str = ""


class Harness:
    def __init__(self) -> None:
        self.results: list[Result] = []

    def record(self, name: str, ok: bool, detail: str = "") -> bool:
        self.results.append(Result(name, "PASS" if ok else "FAIL", detail))
        print(f"{'PASS' if ok else 'FAIL'} | {name} | {detail}", flush=True)
        return ok

    def skip(self, name: str, reason: str) -> None:
        self.results.append(Result(name, "SKIP", reason))
        print(f"SKIP | {name} | {reason}", flush=True)

    def counts(self) -> tuple[int, int, int]:
        passed = sum(1 for r in self.results if r.status == "PASS")
        failed = sum(1 for r in self.results if r.status == "FAIL")
        skipped = sum(1 for r in self.results if r.status == "SKIP")
        return passed, failed, skipped


def hget(headers, name: str):
    """Case- and whitespace-insensitive header read.

    ``headers`` may be an ``http.client.HTTPMessage`` or a plain ``dict``; both
    expose ``items()``. Returns ``None`` when the header is absent.
    """
    if headers is None:
        return None
    target = name.strip().lower()
    for key, value in headers.items():
        if key.strip().lower() == target:
            return value
    return None


def request(base: str, path: str, method: str = "GET", payload=None,
            extra_headers=None, timeout: float = 45.0):
    """Return ``(status, headers, body)``; HTTP errors are returned, not raised."""
    data = json.dumps(payload).encode() if payload is not None else None
    headers = {
        "User-Agent": "buildsmart-live-verify",
        "Accept": "application/json",
        "Cache-Control": "no-cache",
    }
    if data is not None:
        headers["Content-Type"] = "application/json"
    headers.update(extra_headers or {})
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.headers, resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        return exc.code, exc.headers, exc.read().decode("utf-8", "replace")


def id_is_sanitised(raw: str, echoed) -> tuple[bool, str]:
    """Does the echoed request id honour the logging-safety contract?

    Deliberately does not compare against a hard-coded expectation such as
    ``"abcd"``: that ties the check to one implementation detail and produced a
    false FAIL when the server legitimately kept the letters around the payload.
    The contract asserted here is only "unsafe characters are gone, the id still
    fits in a log line, and what survives is traceable back to what was sent".
    """
    if not echoed:
        return False, "header absent"
    if not isinstance(echoed, str):
        return False, f"not a string: {echoed!r}"
    if len(echoed) > MAX_ID_LEN:
        return False, f"length {len(echoed)} > {MAX_ID_LEN}"
    if echoed != echoed.strip():
        return False, f"untrimmed whitespace: {echoed!r}"
    if not SAFE_ID_RE.match(echoed):
        return False, f"outside the safe alphabet: {echoed!r}"
    surviving = sorted(set(echoed) & INJECTION_CHARS)
    if surviving:
        return False, f"injection characters survived: {surviving}"

    expected = "".join(ch for ch in raw if ch in SAFE_ID_CHARS)[:MAX_ID_LEN]
    if echoed == expected:
        return True, repr(echoed)
    # A server-side alphabet narrower than the documented one is acceptable as
    # long as the traceable core survives in order; anything else is a real bug.
    core = "".join(ch for ch in expected if ch.isalnum()).lower()
    if core and core == "".join(ch for ch in echoed if ch.isalnum()).lower():
        return True, f"{echoed!r} (filtered from {expected!r})"
    return False, f"{raw!r} -> {echoed!r}, expected {expected!r}"


def parse_retry_after(value) -> tuple[bool, str]:
    if value is None:
        return False, "missing"
    text = str(value).strip()
    if not text:
        return False, "empty"
    try:
        seconds = int(text)
    except ValueError:
        return False, f"not an integer number of seconds: {text!r}"
    if seconds < 1:
        return False, f"non-positive: {seconds}"
    return True, f"{seconds}s"


def check_headers(harness: Harness, headers) -> None:
    for name, expected in SECURITY_HEADERS:
        actual = hget(headers, name)
        harness.record(f"header {name}", actual == expected, f"{actual!r}")
    for name in ("Permissions-Policy", "Strict-Transport-Security"):
        actual = hget(headers, name)
        harness.record(f"header {name} present", bool(actual), f"{actual!r}")


def check_tracing(harness: Harness, base: str, headers) -> None:
    generated = hget(headers, "X-Request-ID")
    harness.record("X-Request-ID generated", bool(generated), repr(generated))
    elapsed = hget(headers, "X-Response-Time-ms")
    harness.record("X-Response-Time-ms present", elapsed is not None, repr(elapsed))

    probe = "verify-abc-123"
    _status, echo_headers, _body = request(base, "/health", extra_headers={"X-Request-ID": probe})
    echoed = hget(echo_headers, "X-Request-ID")
    harness.record("X-Request-ID echoed verbatim", echoed == probe, repr(echoed))

    hostile = "ab<script>&();cd"
    _status, hostile_headers, _body = request(
        base, "/health", extra_headers={"X-Request-ID": hostile})
    ok, detail = id_is_sanitised(hostile, hget(hostile_headers, "X-Request-ID"))
    harness.record("hostile request id sanitised", ok, detail)


def check_health(harness: Harness, base: str, expect_version, expect_paths):
    status, headers, body = request(base, "/health")
    harness.record("GET /health -> 200", status == 200, f"status={status}")
    try:
        health = json.loads(body)
        harness.record("/health body is JSON", True, f"{len(body)} bytes")
    except ValueError:
        health = {}
        harness.record("/health body is JSON", False, body[:120])
    check_headers(harness, headers)
    check_tracing(harness, base, headers)

    version = health.get("version")
    harness.record("/health reports a version", bool(version), str(version))
    harness.record("/health database ok", health.get("database") == "ok", str(health.get("database")))
    latency = health.get("database_latency_ms")
    harness.record("/health database_latency_ms numeric",
                   isinstance(latency, (int, float)), str(latency))

    status, _headers, spec_body = request(base, "/openapi.json")
    try:
        spec = json.loads(spec_body) if status == 200 else {}
    except ValueError:
        spec = {}
    info = spec.get("info") or {}
    paths = spec.get("paths") or {}
    harness.record("GET /openapi.json -> 200", status == 200, f"status={status}")
    harness.record("openapi title", bool(info.get("title")), str(info.get("title")))
    harness.record("openapi version matches /health",
                   bool(info.get("version")) and info.get("version") == version,
                   f"openapi={info.get('version')!r} health={version!r}")
    if expect_version:
        harness.record(f"version == {expect_version}", version == expect_version, str(version))
    tagless = [f"{path} {method}" for path, ops in paths.items()
               for method, op in ops.items()
               if isinstance(op, dict) and not op.get("tags")]
    harness.record("every operation tagged", not tagless, str(tagless[:5]))
    if expect_paths is not None:
        harness.record(f"openapi path count == {expect_paths}",
                       len(paths) == expect_paths, f"paths={len(paths)}")
    else:
        harness.record("openapi exposes paths", len(paths) > 0, f"paths={len(paths)}")


def check_anonymous(harness: Harness, base: str) -> None:
    for path in ANONYMOUS_MUST_401:
        status, _headers, _body = request(base, path)
        harness.record(f"anonymous {path} -> 401", status == 401, f"status={status}")


def check_throttle(harness: Harness, base: str, attempts: int = 6,
                   max_wait: float = 8.0) -> None:
    """Drive the reset-code limiter until it answers 429, then inspect the reply.

    Bounded on purpose: the old version had ``while status != 429`` with no cap,
    so a limiter that silently stopped firing would have hung the run. The
    mailbox is a throwaway ``@example.com`` address and the only side effect is
    that this address's window is burned -- never point this at a real account.
    """
    mailbox = f"buildsmart.verify.{int(time.time() * 1000)}@example.com"
    codes: list[int] = []
    headers = None
    body = ""
    delay = 0.5
    for _ in range(attempts):
        status, headers, body = request(
            base, "/api/auth/otp/password-reset/request", "POST", {"email": mailbox})
        codes.append(status)
        if status == 429:
            break
        if status >= 500:
            break
        time.sleep(delay)
        delay = min(delay * 2, max_wait)

    harness.record("OTP reset throttle answered 429", 429 in codes, f"codes={codes}")
    if 429 not in codes:
        harness.skip("429 Retry-After", "no 429 observed")
        harness.skip("429 body", "no 429 observed")
        print(f"     note: {mailbox} did not hit the limiter within {attempts} requests",
              flush=True)
        return

    ok, detail = parse_retry_after(hget(headers, "Retry-After"))
    harness.record("429 carries Retry-After", ok, detail)
    try:
        payload = json.loads(body)
        detail_obj = payload.get("detail", "")
    except ValueError:
        payload, detail_obj = {}, ""
    harness.record("429 body is a JSON error envelope",
                   isinstance(payload, dict) and bool(detail_obj), body[:160])
    harness.record("429 body explains the limit",
                   "too many" in str(detail_obj).lower(), str(detail_obj)[:160])
    harness.record("429 HTTP status is exactly 429", codes[-1] == 429, f"codes={codes}")
    print(f"     side effect: {mailbox} has burned its reset window", flush=True)


class FakeHeaders:
    """Stand-in for ``HTTPMessage`` that reproduces the lower-casing behaviour."""

    def __init__(self, pairs, transform):
        self._pairs = [(transform(k), v) for k, v in pairs]

    def items(self):
        return list(self._pairs)


def self_test() -> int:
    """Exercise the harness offline; failures here mean the harness is wrong."""
    pairs = [("X-Frame-Options", "DENY"), ("X-Request-ID", "abc-123"),
             ("Retry-After", "894")]
    failures = 0
    for label, transform in (
        ("lower", str.lower),
        ("upper", str.upper),
        ("title", lambda s: s),
        ("padded", lambda s: f"  {s}  "),
    ):
        headers = FakeHeaders(pairs, transform)
        for name in ("X-Frame-Options", "x-frame-options", "X-FRAME-OPTIONS", "Retry-After"):
            value = hget(headers, name)
            if value is None:
                print(f"FAIL | self-test {label}: {name} not found", flush=True)
                failures += 1
        if hget(headers, "X-Request-ID") != "abc-123":
            print(f"FAIL | self-test {label}: X-Request-ID mismatch", flush=True)
            failures += 1

    cases = [
        ("ab<script>&();cd", "abscriptcd", True),
        ("verify-abc-123", "verify-abc-123", True),
        ("x" * 100, "x" * MAX_ID_LEN, True),
        ("x" * 100, "x" * (MAX_ID_LEN - 1), False),
        # a narrower server-side alphabet is tolerated while the core survives
        ("verify-abc-123", "verifyabc123", True),
        ("clean-id", None, False),
        ("clean-id", "clean id", False),
        ("clean-id", "clean-id\n", False),
        ("clean-id", "other-id", False),
    ]
    for raw, echoed, expected in cases:
        ok, detail = id_is_sanitised(raw, echoed)
        if ok != expected:
            print(f"FAIL | self-test sanitise {raw!r} -> {echoed!r}: {detail}", flush=True)
            failures += 1

    for value, expected in ((894, True), ("894", True), (None, False),
                            ("", False), ("soon", False), (0, False)):
        ok, _detail = parse_retry_after(value)
        if ok != expected:
            print(f"FAIL | self-test retry-after {value!r}: expected {expected}", flush=True)
            failures += 1

    print(f"\nself-test: {'FAILED' if failures else 'OK'} ({failures} harness failure(s))")
    return 1 if failures else 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="verify the live BuildSmart deployment")
    ap.add_argument("--base", default=DEFAULT_BASE, help="base URL (default: production)")
    ap.add_argument("--expect-version", default=None,
                    help="require this exact /health version (default: only assert consistency)")
    ap.add_argument("--expect-paths", type=int, default=None,
                    help="require this exact OpenAPI path count (default: assert > 0)")
    ap.add_argument("--throttle", action="store_true",
                    help="also prove the 429 path; burns one throwaway mailbox window")
    ap.add_argument("--json-report", default=None, help="write the results as JSON here")
    ap.add_argument("--self-test", action="store_true", help="check the harness itself, offline")
    args = ap.parse_args(argv)

    if args.self_test:
        return self_test()

    base = args.base.rstrip("/")
    harness = Harness()
    print(f"target: {base}\n", flush=True)
    try:
        check_health(harness, base, args.expect_version, args.expect_paths)
        check_anonymous(harness, base)
        if args.throttle:
            check_throttle(harness, base)
        else:
            harness.skip("OTP reset throttle", "pass --throttle to drive the 429 path")
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        harness.record("reachable", False, f"{type(exc).__name__}: {exc}")

    passed, failed, skipped = harness.counts()
    print(f"\nSUMMARY: {passed} PASS / {failed} FAIL / {skipped} SKIP", flush=True)
    if args.json_report:
        payload = {
            "checked_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "target": base,
            "summary": {"pass": passed, "fail": failed, "skip": skipped},
            "results": [r.__dict__ for r in harness.results],
        }
        with open(args.json_report, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, indent=2, ensure_ascii=False)
        print(f"report -> {args.json_report}", flush=True)

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
