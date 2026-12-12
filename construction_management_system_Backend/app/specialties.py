"""Controlled construction specialties used alongside the four worker levels.

``none`` is a legal *choice* (the worker has no specialised skill) but it is
deliberately kept out of :data:`SPECIALTIES`: the ten real trades stay the
catalogue, while :data:`SPECIALTY_OPTIONS` is what a picker may offer. Storing
``none`` together with real trades would be contradictory, so
:func:`normalise_specialties` collapses it to ``["none"]`` on its own.
"""
from __future__ import annotations

import json
from typing import Iterable, Optional

SPECIALTIES = (
    "electrical", "plumbing", "welding", "carpentry", "masonry",
    "painting", "tiling", "scaffolding", "roofing", "equipment",
)
# Sentinel meaning "no specialised skill". Not a trade.
NONE_SPECIALTY = "none"
SPECIALTY_OPTIONS = SPECIALTIES + (NONE_SPECIALTY,)
_ALIASES = {
    "electrician": "electrical", "wiring": "electrical", "plumber": "plumbing",
    "carpenter": "carpentry", "bricklaying": "masonry", "bricklayer": "masonry",
    "welder": "welding", "scaffolder": "scaffolding", "machine operator": "equipment",
    # "no speciality" spellings the app / CSV imports may send.
    "no specialty": NONE_SPECIALTY, "no speciality": NONE_SPECIALTY,
    "no specialised skill": NONE_SPECIALTY, "no specialized skill": NONE_SPECIALTY,
    "general": NONE_SPECIALTY, "nil": NONE_SPECIALTY, "n/a": NONE_SPECIALTY,
    "na": NONE_SPECIALTY,
}


def normalise_specialty(value: Optional[str]) -> Optional[str]:
    text = " ".join(str(value or "").strip().lower().replace("-", " ").split())
    if not text:
        return None
    text = _ALIASES.get(text, text)
    if text not in SPECIALTY_OPTIONS:
        raise ValueError("specialty must be one of: " + ", ".join(SPECIALTY_OPTIONS))
    return text


def normalise_specialties(value) -> list[str]:
    if value is None or value == "":
        return []
    if isinstance(value, str):
        try:
            value = json.loads(value)
        except json.JSONDecodeError:
            value = [value]
    if not isinstance(value, Iterable) or isinstance(value, (bytes, dict)):
        raise ValueError("specialties must be a list")
    result: list[str] = []
    for raw in value:
        specialty = normalise_specialty(raw)
        if specialty and specialty not in result:
            result.append(specialty)
    # "none" cannot coexist with real trades — it wins, so the stored value stays
    # unambiguous ("this worker has no speciality").
    if NONE_SPECIALTY in result:
        return [NONE_SPECIALTY]
    return result
