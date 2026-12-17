"""Guard the live-deploy verification harness itself.

These tests exist because the harness once reported seven FAILs against a
healthy deployment: ``http.client`` returns header names the way the server sent
them (uvicorn sends them lower-cased), so a case-sensitive ``dict.get`` missed
``X-Frame-Options``, ``Retry-After`` and friends. A red run of the live check is
only worth reading if the harness is known-good, so the harness is pinned here.
"""
from __future__ import annotations

import scripts.verify_live_deployment as live


class FakeHeaders:
    """Mimics ``http.client.HTTPMessage``: preserves the case it is given."""

    def __init__(self, pairs, transform=lambda key: key):
        self._pairs = [(transform(key), value) for key, value in pairs]

    def items(self):
        return list(self._pairs)


def test_hget_is_case_and_whitespace_insensitive():
    pairs = [("X-Frame-Options", "DENY"), ("Retry-After", "894")]
    for transform in (str.lower, str.upper, lambda key: key, lambda key: f" {key} "):
        headers = FakeHeaders(pairs, transform)
        assert live.hget(headers, "X-Frame-Options") == "DENY"
        assert live.hget(headers, "x-frame-options") == "DENY"
        assert live.hget(headers, " retry-after ") == "894"
    assert live.hget(FakeHeaders(pairs), "X-Request-ID") is None
    assert live.hget(None, "anything") is None


def test_id_is_sanitised_accepts_what_the_server_actually_does():
    # Today's behaviour: surrounding alphanumerics survive, payload is stripped.
    assert live.id_is_sanitised("ab<script>&();cd", "abscriptcd")[0]
    assert live.id_is_sanitised("verify-abc-123", "verify-abc-123")[0]
    # A narrower alphabet is tolerated while the traceable core survives.
    assert live.id_is_sanitised("verify-abc-123", "verifyabc123")[0]
    assert live.id_is_sanitised("x" * 100, "x" * live.MAX_ID_LEN)[0]


def test_id_is_sanitised_rejects_unsafe_or_lossy_echoes():
    assert not live.id_is_sanitised("clean-id", None)[0]
    assert not live.id_is_sanitised("clean-id", "clean id")[0]
    assert not live.id_is_sanitised("clean-id", "clean-id\n")[0]
    assert not live.id_is_sanitised("clean-id", "other-id")[0]
    assert not live.id_is_sanitised("clean-id", "x" * (live.MAX_ID_LEN + 1))[0]
    assert not live.id_is_sanitised("clean-id", "clean\x00id")[0]


def test_parse_retry_after_requires_a_positive_integer():
    assert live.parse_retry_after("894")[0]
    assert live.parse_retry_after(894)[0]
    for bad in (None, "", "soon", "0", "-5"):
        ok, _detail = live.parse_retry_after(bad)
        assert not ok, bad


def test_self_test_passes():
    assert live.self_test() == 0
