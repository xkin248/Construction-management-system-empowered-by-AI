import os
import json
import logging
import platform
import re
import time
import urllib.error
import urllib.request
from collections import defaultdict
from typing import List, Dict, Any, Optional, Tuple
from datetime import date, datetime, timedelta
from pathlib import Path
from dotenv import load_dotenv
from sqlalchemy import func, or_

try:
    import google.generativeai as genai
    GEMINI_AVAILABLE = True
except ImportError:
    GEMINI_AVAILABLE = False

try:
    import joblib
    import numpy as np
    import sklearn
    from sklearn.feature_extraction.text import ENGLISH_STOP_WORDS
    from sklearn.metrics.pairwise import cosine_similarity
    SEMANTIC_AVAILABLE = True
except ImportError:
    SEMANTIC_AVAILABLE = False

logger = logging.getLogger(__name__)

from app.database import get_db
from app.models import (
    Worker, Task, TaskWorker, TaskProgressLog, AttendanceLog, Project,
    PredictionHistory, AIDecisionLog,
)
from app.task_status import TERMINAL_TASK_STATUSES, is_terminal_task_status
from app.task_assignment_status import start_assigned_pending_task
from app.worker_pool import get_project_workers, worker_in_project, get_manager_workers, manager_owns_worker, join_project
from app import trade_levels
from app.trade_levels import (
    TRADE_LEVELS,
    TRADE_LEVEL_DURATION,
    DEFAULT_LEVEL,
    level_duration,
    level_rank,
    trade_level,
)
from app.specialties import normalise_specialty, normalise_specialties

load_dotenv()

GEMINI_API_KEY = os.getenv("GEMINI_API_KEY")
GEMINI_MODEL = os.getenv("GEMINI_MODEL", "gemini-3.6-flash")

# Model rotation. Google retires model ids without notice (gemini-1.5-flash now
# answers 404 for every key, and gemini-2.5-flash is closed to new users), so the
# configured id is treated as the *first* candidate: the first 404 downstream
# promotes the next one for the rest of the process instead of silently falling
# back to keyword rules forever.
GEMINI_MODEL_CANDIDATES: List[str] = []


def _build_model_candidates() -> List[str]:
    # Order matters: the first entry is tried first on a cold start.
    #
    # Measured against the free-tier key used for this project (2026-10): every
    # full "flash" id (3.5/3.6/3.7/3.8, flash-latest) answers 429 for this key,
    # while the *lite* ids still have quota and answer in ~1 s. Putting a lite id
    # right after the configured model means the layer recovers on the same call
    # instead of burning four 429s (and then opening the circuit for two minutes,
    # which made every AI feature look broken). The full ids stay as a quality
    # upgrade path for a billed key, just behind the lite ones.
    raw = [
        (GEMINI_MODEL or "").strip(),
        "gemini-flash-lite-latest",
        "gemini-3.1-flash-lite",
        "gemini-3.5-flash-lite",
        "gemini-3.6-flash",
        "gemini-3.8-flash",
        "gemini-flash-latest",
    ]
    seen: List[str] = []
    for m in raw:
        if m and m not in seen:
            seen.append(m)
    return seen


GEMINI_MODEL_CANDIDATES.extend(_build_model_candidates())
_ACTIVE_MODEL: Optional[str] = None
_RETIRED_MODELS: set = set()

# Gemini 3.x flash ships with thinking enabled, which costs 4-25s per call and
# routinely blew past the caller timeouts (the trade LLM had 8s), so every AI
# feature degraded to its rule-based path. Thinking is disabled by default here;
# set GEMINI_THINKING_BUDGET=-1 to restore the provider default.
GEMINI_THINKING_BUDGET = int(os.getenv("GEMINI_THINKING_BUDGET", "0"))
# Ceiling for the non-trade Gemini calls (safety report, worker ranking and
# progress prediction). They used to be unbounded, which made a slow model hang
# an authenticated request well past the Flutter client's 30s receive timeout.
GEMINI_TIMEOUT_SECONDS = float(os.getenv("GEMINI_TIMEOUT", "15"))

# Batch budget. auto_assign walks every open task and used to fire a Gemini call
# per task (one ranking call plus one trade verdict), so a project with 20 vague
# tasks blocked the request for minutes. A budget caps the LLM work of one batch
# run; whatever is left falls back to the local matcher, which is what the UI
# already renders.
_LLM_BUDGET: Dict[str, Any] = {"calls_left": None, "deadline": None}


def start_llm_budget(max_calls: int, seconds: float) -> None:
    _LLM_BUDGET["calls_left"] = max(0, int(max_calls))
    _LLM_BUDGET["deadline"] = time.time() + max(0.0, float(seconds))


def clear_llm_budget() -> None:
    _LLM_BUDGET["calls_left"] = None
    _LLM_BUDGET["deadline"] = None


def _llm_budget_allows() -> bool:
    calls_left = _LLM_BUDGET.get("calls_left")
    if calls_left is None:
        return True
    deadline = _LLM_BUDGET.get("deadline") or 0.0
    if calls_left <= 0 or time.time() >= deadline:
        return False
    _LLM_BUDGET["calls_left"] = calls_left - 1
    return True

# ── Trade decision thresholds ────────────────────────────────────────────────
# The deterministic pipeline (keyword rules + semantic matcher) is trusted when
# the best candidate scores at least LLM_TRADE_MIN_SCORE and beats the runner-up
# by LLM_TRADE_MIN_GAP. Anything weaker is ambiguous and triggers one Gemini
# verdict; if that verdict is still below SKIP_CONFIDENCE_THRESHOLD the task is
# skipped instead of being assigned to a guessed trade.
LLM_TRADE_MIN_SCORE = 0.5
LLM_TRADE_MIN_GAP = 0.1
SKIP_CONFIDENCE_THRESHOLD = 0.5
# Hard ceiling for the Gemini trade call so a slow API never blocks auto-assign.
LLM_TRADE_TIMEOUT_SECONDS = float(os.getenv("GEMINI_TRADE_TIMEOUT", "8"))

# Forced-JSON prompt for the ambiguous-trade fallback. Kept as one constant so
# tests and future tuning share the same wording.
TRADE_DECISION_PROMPT = """You are a construction trade classifier.
Decide which single trade is required to execute the task below.

Task: {task_text}

Candidate trades: {candidates}

Rules:
- Answer with exactly one trade from the candidate list.
- confidence is a number between 0 and 1 (how sure you are).
- reason is one short English sentence.

Return JSON only, no markdown:
{{"trade": "<candidate>", "confidence": 0.0, "reason": "<short reason>"}}"""

if GEMINI_AVAILABLE and GEMINI_API_KEY:
    genai.configure(api_key=GEMINI_API_KEY)


SYSTEM_PROMPT = """You are BuildSmart AI, a professional construction management assistant. Your role is to help construction managers manage engineering projects efficiently.

Your areas of expertise include:
1. Construction task assignment and workforce scheduling
2. Safety management and risk assessment
3. Progress tracking and reporting
4. Material and equipment management advice
5. Cost control advice

Please respond in concise, professional, and practical language, in English or Malay (English preferred). If specific data is involved, base your analysis on the provided context information."""


# Legacy fine-grained trade vocabulary: canonical fine trade -> keywords matched
# against worker trade strings / task text.
#
# IMPORTANT: this is a *recognition* layer, not the stored value space. Since the
# switch to the four Malaysian skill levels (see ``app/trade_levels.py``) the only
# values ever written to the database are general worker / semi skilled worker /
# skilled worker / foreman. The fine grain is kept because it still carries the
# useful semantic signal (a site manager types "tukang kayu", not "skilled
# worker"); every fine trade is collapsed to a level with
# ``trade_levels.MIGRATION_MAP`` by ``_collapse_to_levels`` before it leaves this
# module.
# (Task text detection uses TASK_KEYWORDS below — narrower, avoids false positives
# like "wall"/"water"/"floor" matching the wrong trade.)
# Fine-grained vocabulary (the abolished 16 groups) lives in
# ``app/trade_levels.py`` as ``LEGACY_FINE_ALIASES`` so there is exactly one
# copy. The keyword matcher still needs the 16 groups to recognise free text,
# then ``_collapse_to_levels`` maps every hit onto a four-level value.
TRADE_ALIASES: Dict[str, List[str]] = dict(trade_levels.LEGACY_FINE_ALIASES)

TASK_KEYWORDS: Dict[str, List[str]] = {
    "carpenter": ["carpenter", "carpentry", "cabinet", "joinery", "timber", "formwork", "framework", "hinge", "door lock", "wooden", "plywood", "木工", "橱柜", "tukang kayu", "pertukangan", "kabinet", "bingkai", "marquetry", "inlay", "cabinetmaker"],
    "electrical": ["electrical", "electrician", "wiring", "cable", "lighting", "db panel", "cctv", "camera", "network cable", "socket", "breaker", "conduit", "switch", "ceiling fan", "电工", "电线", "照明", "elektrik", "pendawaian", "juruelektrik", "lampu", "kabel", "wirer", "wireman"],
    "plumbing": ["plumbing", "plumber", "pipe", "water pipe", "sanitary", "chiller", "flush", "valve", "mixer", "tap", "shower", "faucet", "toilet", "drain", "sewer", "水管", "管道", "给排水", "paip", "tukang paip", "pili", "longkang", "sewage", "septic", "sump", "plumb", "piping", "drainage", "sink"],
    "masonry": ["masonry", "mason", "brick", "block", "concrete", "rebar", "stucco", "plaster", "砌砖", "砖墙", "混凝土", "bata", "tembok", "konkrit", "simen", "bancuh", "asas", "terrazzo", "reinforc", "post tension", "curbstone", "kiln", "cement patcher", "furnace mason", "refractory"],
    "painting": ["painting", "paint", "emulsion", "primer", "coat", "varnish", "油漆", "粉刷", "涂料", "mengecat", "pengecat", "wallpaper", "wallpapering", "decorator"],
    "welding": ["welding", "weld", "steel", "metal", "railing", "column", "erect", "焊接", "钢结构", "kimpal", "pengimpal", "keluli", "solder", "soldering", "brazing", "boilermaker", "sub arc", "arc weld", "spot weld", "boiler installer", "boiler mechanic"],
    "hvac": ["hvac", "air conditioning", "aircon", "cooling", "ventilation", "ahu", "duct", "refrigerant", "vent", "air vent", "暖通", "空调", "通风", "penghawa dingin", "penyaman udara", "pengudaraan", "boiler", "furnace", "stoker", "refrigeration", "cold room"],
    "roofing": ["roofing", "roofer", "roof", "shingle", "membrane", "waterproof", "bitumen", "屋顶", "屋面", "bumbung", "atap"],
    "tiling": ["tiling", "tile", "tiler", "ceramic", "grout", "backsplash", "瓷砖", "地砖", "jubin", "mozek"],
    "drywall": ["drywall", "sheetrock", "gypsum", "taper", "partition", "ceiling board", "隔墙", "石膏板", "dinding kering", "gipsum", "papan gypsum"],
    "glazing": ["glazing", "glazier", "glass", "window", "玻璃", "门窗", "kaca", "tingkap"],
    "flooring": ["flooring", "floor", "linoleum", "carpet", "vinyl", "laminate", "epoxy", "wooden floor", "grind", "grinding", "地板", "地毯", "lantai", "vinil", "lamina", "permaidani"],
    "equipment": ["equipment", "operator", "excavator", "bulldozer", "backhoe", "crane", "grader", "shovel", "dozer", "pile", "forklift", "concrete pump", "挖掘机", "推土机", "jengkaut", "kren", "jentera", "operator jentera"],
    "laborer": ["laborer", "labourer", "helper", "trench", "digger", "craft", "clean", "debris", "scaffold", "scaffolding", "barrier", "demolish", "demolition", "carry", "haul", "unload", "jackhammer", "signage", "breaking", "chipping", "rubble", "sweep", "搬运", "杂工", "普工", "buruh", "pekerja kasar", "pembantu", "perancah", "perobohan", "detailer", "wash", "washer", "landscap", "shrub", "sod", "planter", "groundskeep", "lawn", "mover", "loader", "sign post", "sign board", "sign installation", "material handler", "cargo handler", "package handler", "freight handler"],
    "insulation": ["insulation", "insulator", "insulate", "rockwool", "fiberglass", "foam", "cavity", "保温", "隔热", "penebat", "penebat haba", "busa", "gentian kaca", "asbestos", "hazardous", "abatement"],
    "supervision": ["superintendent", "supervisor", "foreman", "coordinator", "manager", "inspection", "inspector", "inspect", "fire extinguisher", "compliance", "sampling", "监工", "巡查", "penyelia", "penyelia tapak", "pemeriksa", "pemantauan", "mandor"],
}

# Seed keywords used by the dataset-trained semantic matcher (mirror of build_trade_matcher.py).
SEED_KEYWORDS: Dict[str, List[str]] = {
    "carpenter": ["carpenter", "cabinet", "joinery", "timber", "wood", "wooden", "plywood", "formwork", "framework", "carpentry", "hinge", "door lock", "partition wall", "sheathing", "stud", "木工", "橱柜", "tukang kayu", "pertukangan", "kabinet", "bingkai", "marquetry", "inlay", "cabinetmaker"],
    "electrical": ["electrician", "electrical", "electric", "wiring", "cable", "lighting", "db panel", "cctv", "camera", "network cable", "socket", "breaker", "conduit", "switch", "ceiling fan", "电工", "电线", "照明", "elektrik", "pendawaian", "juruelektrik", "lampu", "kabel", "wirer", "wireman"],
    "plumbing": ["plumber", "plumbing", "pipe", "water pipe", "sanitary", "chiller", "flush", "valve", "mixer", "tap", "shower", "faucet", "toilet", "drain", "sewer", "水管", "管道", "给排水", "paip", "tukang paip", "pili", "longkang", "sewage", "septic", "sump", "plumb", "piping", "drainage", "sink"],
    "masonry": ["mason", "masonry", "brick", "block", "concrete", "rebar", "stucco", "砌砖", "砖墙", "混凝土", "bata", "tembok", "konkrit", "simen", "bancuh", "asas", "terrazzo", "reinforcing", "post tension", "curbstone", "kiln", "granite", "cement patcher", "furnace mason", "refractory"],
    "painting": ["painter", "painting", "paint", "emulsion", "primer", "coat", "varnish", "stain", "lacquer", "sealer", "topcoat", "polyurethane", "stair rail", "handrail", "furniture", "trim", "油漆", "粉刷", "涂料", "mengecat", "pengecat", "cat dinding", "wallpaper", "wallpapering", "decorator"],
    "welding": ["welder", "welding", "weld", "steel", "metal", "ironworker", "railing", "column", "erect", "焊接", "钢结构", "kimpal", "pengimpal", "keluli", "solder", "soldering", "brazing", "boilermaker", "sub arc", "arc weld", "spot weld", "boiler installer", "boiler mechanic"],
    "hvac": ["hvac", "air conditioning", "aircon", "cooling", "ventilation", "ahu", "duct", "refrigerant", "vent", "air vent", "暖通", "空调", "通风", "penghawa dingin", "penyaman udara", "pengudaraan", "boiler", "furnace", "stoker", "refrigeration", "stationary engineer"],
    "roofing": ["roofer", "roofing", "roof", "shingle", "membrane", "waterproof", "bitumen", "屋顶", "屋面", "bumbung", "atap"],
    "tiling": ["tile", "tiler", "tiling", "ceramic", "grout", "backsplash", "瓷砖", "地砖", "jubin", "mozek"],
    "drywall": ["drywall", "sheetrock", "gypsum", "taper", "partition", "ceiling board", "隔墙", "石膏板", "dinding kering", "gipsum", "papan gypsum"],
    "glazing": ["glazier", "glass", "window", "glazing", "玻璃", "门窗安装", "kaca", "tingkap"],
    "flooring": ["floor", "flooring", "linoleum", "carpet", "vinyl", "laminate", "epoxy", "wooden floor", "grind", "grinding", "地板", "地毯", "lantai", "vinil", "lamina", "permaidani"],
    "equipment": ["operator", "excavator", "bulldozer", "backhoe", "crane", "grader", "shovel", "dozer", "pile", "forklift", "concrete pump", "挖掘机", "推土机", "jengkaut", "kren", "jentera", "operator jentera"],
    "laborer": ["laborer", "labourer", "helper", "trench", "digger", "craft", "clean", "debris", "scaffold", "scaffolding", "barrier", "demolish", "demolition", "carry", "haul", "unload", "jackhammer", "signage", "breaking", "chipping", "rubble", "sweep", "搬运", "杂工", "普工", "buruh", "pekerja kasar", "pembantu", "perancah", "perobohan", "detailer", "wash", "washer", "landscap", "shrub", "sod", "planter", "groundskeep", "lawn", "mover", "loader", "sign post", "sign board", "sign installation", "material handler", "cargo handler", "package handler", "freight handler"],
    "insulation": ["insulation", "insulator", "insulate", "rockwool", "fiberglass", "foam", "cavity", "保温", "隔热", "penebat", "penebat haba", "busa", "gentian kaca", "asbestos", "hazardous", "abatement", "radiological"],
    "supervision": ["superintendent", "supervisor", "foreman", "coordinator", "manager", "inspection", "inspector", "inspect", "fire extinguisher", "compliance", "sampling", "工地主任", "监工", "巡查", "penyelia", "penyelia tapak", "pemeriksa", "pemantauan", "mandor"],
}

# Standard estimated task duration (workdays) per trade level, used by
# dataset-augmented progress prediction. Keyed by the four skill levels; the
# values themselves live in app/trade_levels.py so there is a single table.
# (The old 16 fine trades are gone: ``level_duration()`` still accepts a legacy
# value and resolves it through the migration map, so old rows keep estimating.)
TRADE_DURATION: Dict[str, float] = dict(TRADE_LEVEL_DURATION)

_SEMANTIC_STOP = (
    set("the a an and or for with of to in on at by from into onto under over install installing new fix apply lay test check do make set up build construction project work task done ready please need want using use".split())
    | set("yang dan di ke dari ini itu untuk dengan pada atau adalah tidak saya anda kami pasang memasang baiki membaiki periksa memeriksa kerja bekerja projek tugas siap perlu mahu guna menggunakan buat membuat baru letak meletakkan uji menguji pengujian kawasan bangunan semua akan sudah boleh ada tanpa selepas sebelum antara dalam jadual sila mohon bantu".split())
    | (set(ENGLISH_STOP_WORDS) if SEMANTIC_AVAILABLE else set())
)

_TRADE_MATCHER: Any = None
_TRADE_CLASSIFIER: Any = None

# Supervised classifier settings. The classifier is the primary decision maker;
# the keyword rules stay as a hard prior and the profile matcher as the degraded
# path (older artefact, missing file, unexpected sklearn version, ...).
TRADE_CLASSIFIER_PRIOR_WEIGHT = 0.5   # +50% probability when a rule keyword hits
TRADE_CLASSIFIER_SKIP_PROB = 0.25     # below this with no keyword hit -> "skip"
# Balanced One-vs-Rest columns put their intercept at the positive rate, so a
# text the model has never seen scores ~0.45 on the majority trade ("test" ->
# electrical 0.47) and would clear any sensible threshold. Below this share of
# in-vocabulary word tokens the classifier signal is treated as absent, whatever
# the probability says. Vague titles then take the historical low-confidence path
# (LLM worker suggestion) instead of a coin-flip trade.
TRADE_CLASSIFIER_MIN_COVERAGE = 0.34
# The softmax multiclass bundle does not inflate unseen text the way One-vs-Rest
# does, so it keeps the historical no-guard behaviour for any text that shares at
# least a few in-vocabulary words. It still has to reject text that shares *no*
# word with the training vocabulary at all: "test/test" scores 0.37 -> electrical
# on coverage 0.00 and used to be auto-assigned to the first electrician.
TRADE_CLASSIFIER_MIN_COVERAGE_SINGLE = 0.10

# Multi-label decision rule (only used when the classifier artefact is a
# One-vs-Rest model, i.e. ``label_mode == "multi"``). Kept in sync with
# scripts/build_trade_matcher.py: the artefact carries its own tuned values, these
# are the fallback for old bundles. Tuned on dev (seed 42); valid is untouched.
TRADE_MULTI_THRESHOLD = 0.30          # absolute floor for a secondary label
TRADE_MULTI_MARGIN = 0.30             # secondary must reach 30 % of the winner


# ── Artefact ↔ runtime alignment ─────────────────────────────────────────────
# Both joblib bundles are pickles of scikit-learn estimators, so they only behave
# like the validated models when they are loaded under the same scikit-learn /
# numpy pair that produced them. That mismatch used to be swallowed by a bare
# ``except`` and the pipeline silently fell back to keywords, which means a
# retrained model could ship and never actually run. Every load now records its
# outcome in MODEL_STATUS, warns loudly, and is surfaced on /health and in the
# startup log, so "the semantic layer is not running" is visible.
MODEL_ARTIFACTS = {
    "trade_matcher": "trade_matcher.joblib",
    "trade_classifier": "trade_classifier.joblib",
}

MODEL_STATUS: Dict[str, Dict[str, Any]] = {
    name: {"state": "not_loaded", "path": None, "built_with": None,
           "error": None, "loaded": False}
    for name in MODEL_ARTIFACTS
}


def runtime_versions() -> Dict[str, Optional[str]]:
    """Versions of the libraries that own the pickle format, as installed here."""
    return {
        "scikit-learn": getattr(sklearn, "__version__", None) if SEMANTIC_AVAILABLE else None,
        "numpy": getattr(np, "__version__", None) if SEMANTIC_AVAILABLE else None,
        "joblib": getattr(joblib, "__version__", None) if SEMANTIC_AVAILABLE else None,
        "python": platform.python_version(),
    }


def _pickle_sklearn_version(bundle: Any) -> Optional[str]:
    """Read the version stamp scikit-learn writes into every pickled estimator."""
    stack, seen = [bundle], set()
    while stack:
        cur = stack.pop()
        if id(cur) in seen:
            continue
        seen.add(id(cur))
        version = getattr(cur, "_sklearn_version", None)
        if isinstance(version, str):
            return version
        if isinstance(cur, dict):
            stack.extend(cur.values())
        elif isinstance(cur, (list, tuple, set)):
            stack.extend(cur)
        elif hasattr(cur, "__dict__") and not isinstance(cur, type):
            stack.extend(vars(cur).values())
    return None


def _artifact_build_info(bundle: Any) -> Dict[str, Any]:
    """Build-time library versions recorded next to the estimator."""
    raw = bundle.get("meta") if isinstance(bundle, dict) else None
    meta = dict(raw) if isinstance(raw, dict) else {}
    if not meta.get("scikit-learn"):
        stamped = _pickle_sklearn_version(bundle)
        if stamped:
            meta["scikit-learn"] = stamped
            meta.setdefault("source", "pickle_stamp")
    return meta


def _load_artifact(name: str) -> Any:
    """Load one joblib artefact, recording (never hiding) why it failed."""
    entry = MODEL_STATUS[name]
    path = Path(__file__).resolve().parent.parent / "data" / MODEL_ARTIFACTS[name]
    entry["path"] = str(path)

    if not SEMANTIC_AVAILABLE:
        entry.update({
            "state": "unavailable", "loaded": False,
            "error": "scikit-learn / joblib cannot be imported in this environment",
        })
        logger.warning("Model artefact %s disabled: %s", name, entry["error"])
        return None

    try:
        bundle = joblib.load(path)
    except FileNotFoundError:
        entry.update({"state": "missing", "loaded": False,
                      "error": f"file not found: {path}"})
        logger.warning(
            "Model artefact %s is MISSING at %s - task analysis falls back to "
            "keyword rules.", name, path,
        )
        return None
    except Exception as exc:
        entry.update({"state": "failed", "loaded": False,
                      "error": f"{type(exc).__name__}: {str(exc).splitlines()[0]}"})
        logger.warning(
            "Model artefact %s FAILED to load from %s (%s) - task analysis falls "
            "back to keyword rules. Rebuild it with scripts/build_trade_matcher.py "
            "under the versions pinned in requirements.txt.", name, path, entry["error"],
        )
        return None

    entry["built_with"] = _artifact_build_info(bundle) or None
    entry["loaded"] = True
    built_sklearn = (entry["built_with"] or {}).get("scikit-learn")
    runtime_sklearn = runtime_versions().get("scikit-learn")

    if built_sklearn and runtime_sklearn and built_sklearn != runtime_sklearn:
        entry.update({
            "state": "version_mismatch",
            "error": f"built with scikit-learn {built_sklearn}, runtime has {runtime_sklearn}",
        })
        logger.warning(
            "Model artefact %s was built with scikit-learn %s but this runtime has "
            "%s (%s). It loaded, but its predictions may differ from the validated "
            "ones - rebuild the artefact under the pinned versions.",
            name, built_sklearn, runtime_sklearn, path,
        )
    else:
        entry.update({"state": "loaded", "error": None})
        logger.info(
            "Model artefact %s loaded (built with scikit-learn %s).",
            name, built_sklearn or "unknown",
        )
    return bundle


def _load_trade_matcher():
    """Lazily load the dataset-trained task->trade semantic matcher (joblib)."""
    global _TRADE_MATCHER
    if _TRADE_MATCHER is not None:
        return _TRADE_MATCHER or None
    _TRADE_MATCHER = _load_artifact("trade_matcher") or False
    return _TRADE_MATCHER or None


def _load_trade_classifier():
    """Lazily load the supervised trade classifier (``data/trade_classifier.joblib``).

    Returns ``None`` (never raises) when the artefact is absent or cannot be
    deserialised, so a missing/old model degrades to the keyword + profile path
    instead of breaking task analysis. The reason is recorded in MODEL_STATUS and
    logged as a warning rather than silently swallowed.
    """
    global _TRADE_CLASSIFIER
    if _TRADE_CLASSIFIER is not None:
        return _TRADE_CLASSIFIER or None
    _TRADE_CLASSIFIER = _load_artifact("trade_classifier") or False
    return _TRADE_CLASSIFIER or None


def model_status() -> Dict[str, Any]:
    """Load both artefacts (cached) and report how well they match this runtime."""
    _load_trade_matcher()
    _load_trade_classifier()
    degraded = [n for n, e in MODEL_STATUS.items() if not e["loaded"]]
    mismatched = [n for n, e in MODEL_STATUS.items() if e["state"] == "version_mismatch"]
    return {
        "runtime": runtime_versions(),
        "artifacts": {name: dict(entry) for name, entry in MODEL_STATUS.items()},
        "degraded": degraded,
        "version_mismatch": mismatched,
        "all_loaded": not degraded,
    }


def log_model_status() -> Dict[str, Any]:
    """Startup self-check: one explicit log line per artefact, error when degraded."""
    status = model_status()
    if status["degraded"]:
        logger.error(
            "SEMANTIC MODEL DEGRADED - %s could not be loaded, so task analysis runs "
            "on keyword rules only. Causes: %s",
            ", ".join(status["degraded"]),
            "; ".join(f"{n} -> {MODEL_STATUS[n]['error']}" for n in status["degraded"]),
        )
    else:
        logger.info(
            "Semantic models loaded: %s. Runtime %s.",
            ", ".join(f"{n} (built %s)" % (MODEL_STATUS[n]["built_with"] or {}).get("scikit-learn", "?")
                      for n in MODEL_STATUS),
            status["runtime"].get("scikit-learn"),
        )
    for name in status["version_mismatch"]:
        logger.warning("Artefact %s / runtime version skew: %s", name, MODEL_STATUS[name]["error"])
    return status


def reset_model_cache() -> None:
    """Forget the cached artefacts so the next call reloads them (tests/self-check)."""
    global _TRADE_MATCHER, _TRADE_CLASSIFIER
    _TRADE_MATCHER = None
    _TRADE_CLASSIFIER = None
    for entry in MODEL_STATUS.values():
        entry.update({"state": "not_loaded", "loaded": False,
                      "built_with": None, "error": None})


def _clean_text(text: str) -> str:
    t = re.sub(r"[^a-zA-Z0-9\u4e00-\u9fff ]+", " ", str(text).lower())
    return re.sub(r"\s+", " ", t).strip()


def _classifier_trade_scores(task_text: str) -> Dict[str, float]:
    """Return {canonical_trade: probability} from the supervised classifier.

    Handles both artefact layouts: the historical single-label multiclass model
    (one probability per class, columns aligned with ``classes_``) and the
    multi-label One-vs-Rest model (one probability per canonical trade, columns
    aligned with ``trade_names``). Empty dict when the classifier is unavailable,
    the text is empty after cleaning, or prediction fails - callers must treat
    that as "degrade".
    """
    bundle = _load_trade_classifier()
    if not bundle:
        return {}
    try:
        text = _clean_text(task_text)
        if not text:
            return {}
        probs = np.asarray(bundle["model"].predict_proba([text]))
        if probs.ndim == 1:                     # defensive: single-column output
            probs = probs.reshape(1, -1)
        row = probs[0]
        names = bundle.get("trade_names")
        if not names:
            names = [str(c) for c in getattr(bundle["model"], "classes_", [])]
        if len(names) != len(row):
            # A single-class OvR artefact collapses to one column; nothing usable.
            return {}
        return {str(name): float(p) for name, p in zip(names, row)}
    except Exception:
        return {}


def _classifier_token_coverage(task_text: str) -> float:
    """Share of the text's word tokens that the classifier vocabulary knows.

    A One-vs-Rest probability is only meaningful when the text shares tokens with
    the training corpus; an all-unknown title still produces ~0.45 on the biggest
    class. ``1.0`` is returned whenever the vocabulary cannot be inspected, so a
    degraded artefact keeps the historical (probability-only) behaviour.
    """
    bundle = _load_trade_classifier() or {}
    model = bundle.get("model")
    try:
        features = model.named_steps["features"]
        analysers = dict(features.transformer_list)
        if "word" in analysers:
            vectorizer = analysers["word"]
        else:  # plain TfidfVectorizer pipeline
            vectorizer = model.named_steps["features"]
        tokens = vectorizer.build_analyzer()(task_text or "")
        vocabulary = vectorizer.vocabulary_
    except Exception:
        return 1.0
    if not tokens:
        return 0.0
    return sum(1.0 for token in tokens if token in vocabulary) / len(tokens)


def _classifier_trade_decision(
    task_text: str,
    keyword_trades: set,
    trace: Optional[Dict[str, Any]] = None,
) -> Optional[set]:
    """Decide the trade from the supervised classifier.

    Rules (in order):

    * no classifier available -> ``None`` so the caller falls back to the legacy
      keyword + profile pipeline;
    * keyword hits act as a prior (+``TRADE_CLASSIFIER_PRIOR_WEIGHT`` of the
      probability) because the rule layer is hand-checked domain knowledge, but
      they can no longer *own* a trade on their own: a title like
      ``precast concrete ironworker`` hits masonry keywords while the classifier
      knows it is a welding occupation;
    * **multi-label artefacts** return *every* trade above the decision rule
      (``threshold`` + ``margin``, stored in the bundle and tuned on dev): a
      dual-trade task such as ``wall to wall carpet installer`` (tiling +
      flooring) gets both, instead of the argmax coin flip the single-label model
      had to make. Single-label artefacts keep the historical argmax behaviour,
      so old bundles remain valid;
    * when the winning probability is below ``TRADE_CLASSIFIER_SKIP_PROB`` and no
      keyword fired, return an empty set ("unassignable"): we prefer the existing
      low-confidence path (LLM worker suggestion) over a coin-flip guess.
    """
    scores = _classifier_trade_scores(task_text)
    if not scores:
        return None
    bundle = _load_trade_classifier() or {}
    label_mode = bundle.get("label_mode", "single")
    rule = bundle.get("decision") or {}
    fused = {
        trade: prob * (1.0 + TRADE_CLASSIFIER_PRIOR_WEIGHT if trade in keyword_trades else 1.0)
        for trade, prob in scores.items()
    }
    best = max(fused, key=lambda t: fused[t])
    best_prob = float(scores.get(best, 0.0))
    best_fused = float(fused[best])
    coverage = _classifier_token_coverage(task_text)

    # The coverage guard exists for the One-vs-Rest model, whose balanced columns
    # score ~0.45 on out-of-vocabulary text. The historical multiclass model is
    # softmax-normalised and mostly immune, but not fully: text sharing no word
    # with the vocabulary still lands on a trade (~0.37). Hence two floors - the
    # strict one for One-vs-Rest, a near-zero one for softmax - so the
    # pre-registered results are not disturbed (a strict floor on single-label
    # takes valid 92.8 % -> 89.2 %).
    if label_mode == "multi":
        coverage_floor = TRADE_CLASSIFIER_MIN_COVERAGE
    else:
        # Single-label softmax: only reject text with (almost) no in-vocabulary
        # word, so a placeholder like "test/test" cannot claim a real trade while
        # ordinary tasks keep the pre-registered behaviour.
        coverage_floor = TRADE_CLASSIFIER_MIN_COVERAGE_SINGLE

    if not keyword_trades and coverage < coverage_floor:
        if trace is not None:
            trace.clear()
            trace.update({
                "source": "skip",
                "confidence": 0.0,
                "llm_used": False,
                "llm_reason": None,
                "classifier_top": best,
                "classifier_prob": round(best_prob, 4),
                "label_mode": label_mode,
                "classifier_set": [],
                "coverage": round(coverage, 3),
            })
        return set()

    picked = {best}
    if label_mode == "multi":
        threshold = float(rule.get("threshold", TRADE_MULTI_THRESHOLD))
        margin = float(rule.get("margin", TRADE_MULTI_MARGIN))
        # Only trade pairs the training taxonomy actually declares ambiguous may
        # grow a second label; an unguarded threshold promotes a random runner-up
        # ("automobile detailer" -> laborer + painting) and costs more exact-set
        # matches than it wins. An empty/missing pair list keeps the plain rule
        # so older artefacts still behave.
        pairs = {tuple(sorted(p)) for p in (rule.get("pairs") or [])}
        picked = {best}
        for trade, value in fused.items():
            if trade == best:
                continue
            if pairs and tuple(sorted((best, trade))) not in pairs:
                continue
            if value >= threshold and value >= margin * best_fused:
                picked.add(trade)

    if trace is not None:
        trace.clear()
        trace.update({
            "source": "classifier",
            "confidence": best_prob,
            "llm_used": False,
            "llm_reason": None,
            "classifier_top": best,
            "classifier_prob": round(best_prob, 4),
            "label_mode": label_mode,
            "classifier_set": sorted(picked),
        })
    if not keyword_trades and best_prob < TRADE_CLASSIFIER_SKIP_PROB:
        if trace is not None:
            trace["source"] = "skip"
            trace["confidence"] = 0.0
            trace["classifier_set"] = []
        return set()
    return picked


def _semantic_trade_scores(task_text: str) -> Dict[str, float]:
    """Return {canonical_trade: score(0-1)} using the dataset-trained model.
    Score combines TF-IDF cosine similarity (normalised) with direct
    seed/entry keyword hits. Empty dict if the model is unavailable.
    """
    matcher = _load_trade_matcher()
    if not matcher:
        return {}
    try:
        vec = matcher["vectorizer"]
        names = matcher["trade_names"]
        X = matcher["trade_vectors"]
        q_text = _clean_text(task_text)
        q_tokens = set(q_text.split()) - _SEMANTIC_STOP
        if not q_tokens:
            return {}
        q = vec.transform([q_text])
        sims = cosine_similarity(q, X)[0]
        denom = float(sims.max() - sims.min())
        sims_norm = (sims - sims.min()) / denom if denom > 1e-9 else np.zeros_like(sims)
        seed_hits = np.array([
            len(q_tokens & set(_clean_text(" ".join(SEED_KEYWORDS.get(g, []))).split()))
            for g in names
        ])
        # NOTE: previously there was an `entry_hits` term using
        # `q_tokens - seed_tokens`, which is an ANTI-metric that returned the same
        # value for every trade and added a flat 0.35 floor to ALL trades. That
        # destroyed score discrimination: e.g. "electric" scored 0.35 for every
        # trade, and max() then picked the alphabetically-first 'carpenter',
        # mis-assigning electrical tasks to carpenters. The model ships no entry
        # vocab, so we drop that term entirely.
        n = max(len(q_tokens), 1)
        # Score = normalised TF-IDF similarity + seed-hit bonus. The bonus has two
        # parts: a ratio term (proportion of query tokens that hit this trade's
        # seeds) and a flat hit term (at least one seed hit always boosts). The flat
        # term keeps short queries like "electric point" (1 seed hit / 2 tokens =
        # 0.4 ratio) above the 0.5 output floor.
        final = sims_norm + 0.6 * np.minimum(seed_hits / n, 1.0) + 0.4 * np.minimum(seed_hits, 1.0)
        # Drop near-flat scores so a non-discriminating query does not produce a
        # false "best trade". Keep only trades with a meaningful signal.
        return {g: float(s) for g, s in zip(names, final) if s >= 0.5}
    except Exception:
        return {}


def _detect_trade_groups(task_text: str) -> set:
    """Return canonical trade groups whose TASK keywords appear in task text."""
    return {
        group for group, keywords in TASK_KEYWORDS.items()
        if any(kw in task_text for kw in keywords)
    }


def _assignment_trade_groups(task_text: str) -> set:
    """Recognise whole trade words, including common plurals and known stems."""
    text = (task_text or "").casefold()
    stems = {"plumb", "weld", "reinforc", "waterproof", "paint", "roof", "tile", "plaster", "bricklay"}
    result = set()
    for group, keywords in TASK_KEYWORDS.items():
        for keyword in keywords:
            keyword = keyword.casefold()
            if not keyword.isascii():
                match = keyword in text
            else:
                suffix = r"\w*" if keyword in stems else r"s?"
                match = bool(re.search(r"(?<!\w)" + re.escape(keyword) + suffix + r"(?!\w)", text))
            if match:
                result.add(group)
                break
    if re.search(r"(?<!\w)(?:electric(?:al|ian|ians)?|electricity)(?!\w)", text):
        result.add("electrical")
    if re.search(r"(?<!\w)(?:pipework|pipefitting|pipefitters?)(?!\w)", text):
        result.add("plumbing")
    if re.search(r"(?<!\w)(?:woodwork|woodworking)(?!\w)", text):
        result.add("carpenter")
    if re.search(r"(?<!\w)bricklay\w*(?!\w)", text):
        result.add("masonry")
    if re.search(r"(?<!\w)(?:scaffold|scaffolding|scaffolder|perancah)s?(?!\w)", text) or "脚手架" in text:
        result.add("scaffolding")
    return result


def resolve_assignment_specialty(title: str, description: str, explicit: str | None,
                                  required_level: str | None) -> tuple:
    """Use explicit specialty first; infer only an unambiguous known craft.

    General and semi-skilled workers are not required to have specialties.
    Ambiguity or a conflict is a reason to ask the manager, not to guess.
    This deterministic path never invokes an external model.
    """
    selected = normalise_specialty(explicit)
    if selected is None:
        return None, "Choose a specialty or explicitly select None."
    mapped = {"carpenter": "carpentry", "scaffolder": "scaffolding"}
    known = {"electrical", "plumbing", "welding", "carpentry", "masonry",
             "painting", "tiling", "scaffolding", "roofing", "equipment"}
    task_text = f"{title or ''} {description or ''}"
    groups = _assignment_trade_groups(task_text)
    found = {mapped.get(g, g) for g in groups} & known
    if selected == "none":
        unsupported_terms = (
            "hvac", "air conditioning", "aircon", "drywall", "sheetrock",
            "gypsum", "glazier", "glazing", "insulation", "insulator", "linoleum", "flooring",
        )
        text = task_text.casefold()
        if any(re.search(r"(?<!\w)" + re.escape(term) + r"s?(?!\w)", text)
               for term in unsupported_terms):
            return None, "Task mentions a trade not in the Specialty list; select a specialty or assign manually."
        if len(found) > 1:
            return None, "Task mentions multiple specialties; select the required specialty."
        return (next(iter(found)) if found else None), None
    if found and selected not in found:
        return None, "Task text conflicts with the selected specialty; check the requirement."
    return selected, None


def effective_assignment_level(required_level, explicit_specialty, inferred_specialty):
    """Trade keywords with None require at least semi-skilled support."""
    if (normalise_specialty(explicit_specialty) == "none" and inferred_specialty
            and level_rank(required_level) < level_rank("semi skilled worker")):
        return "semi skilled worker"
    return trade_levels.trade_level(required_level)


def assignment_worker_matches(worker, required_level, specialty):
    """One eligibility rule for preview, commit and existing-task assignment."""
    rank = level_rank(worker.trade)
    required_rank = level_rank(required_level)
    if not rank or (required_rank and rank < required_rank):
        return False
    if not specialty:
        return True
    skills = normalise_specialties(worker.specialties)
    if specialty in skills:
        return True
    # General/semi-skilled profiles do not record specialties. Allow them as
    # support only when the required or inferred level allows it;
    # their profile must not be represented as a certified trade match.
    return bool(required_rank and required_rank <= 2 and rank <= 2 and
                (not skills or skills == ["none"]))


def assignment_worker_sort_key(worker, required_level, specialty, active_tasks=0):
    rank = level_rank(worker.trade)
    required_rank = level_rank(required_level)
    exact_level = 0 if required_rank and rank == required_rank else 1
    specialty_match = 0 if specialty and specialty in normalise_specialties(worker.specialties) else 1
    if not required_rank:
        return (specialty_match if specialty else 0, rank, active_tasks, worker.worker_id)
    return (exact_level, specialty_match, rank, active_tasks, worker.worker_id)


def worker_active_workloads(db, workers, manager_id, project_id, exclude_task_id=None):
    """Count distinct unfinished tasks visible to this manager, never attendance."""
    ids = [worker.worker_id for worker in workers]
    result = {wid: {"active_task_count": 0, "other_project_task_count": 0} for wid in ids}
    if not ids or not manager_id:
        return result
    query = (db.query(Task.task_id, Task.project_id, Task.assigned_worker_id, TaskWorker.worker_id)
             .join(Project, Project.project_id == Task.project_id)
             .outerjoin(TaskWorker, TaskWorker.task_id == Task.task_id)
             .filter(Project.manager_id == manager_id,
                     or_(Task.assigned_worker_id.in_(ids), TaskWorker.worker_id.in_(ids)),
                     or_(Task.status.is_(None), ~func.lower(func.trim(Task.status)).in_(TERMINAL_TASK_STATUSES))))
    if exclude_task_id is not None:
        query = query.filter(Task.task_id != exclude_task_id)
    tasks_by_worker = {wid: set() for wid in ids}
    other_by_worker = {wid: set() for wid in ids}
    for task_id, task_project_id, primary, member in query.all():
        for wid in {primary, member} & result.keys():
            tasks_by_worker[wid].add(task_id)
            if task_project_id != project_id:
                other_by_worker[wid].add(task_id)
    for wid in ids:
        result[wid] = {"active_task_count": len(tasks_by_worker[wid]),
                       "other_project_task_count": len(other_by_worker[wid])}
    return result


# Toggle for the family rules below (kept as a module flag so the evaluation
# scripts can measure the classifier both with and without them).
_STRUCTURED_RULES = True

# Compound title families where the deciding token is the head noun, and where
# bag-of-words similarity is structurally blind. Each entry: (regex, trade).
# Rationale for every family:
#   * boilermaker / boiler installer / boiler mechanic are pressure-vessel
#     fabricators, i.e. the welding group - not HVAC ("boiler operator" is,
#     which is why the rule needs the occupational suffixes);
#   * <cargo|package|freight|material> handler moves goods - a laborer, not an
#     insulator (insulation only owns *hazardous* material handling);
#   * wallpaper hangers are painters (the dataset files them under painting);
#   * a soldering / brazing / arc machine operator is a welding trade even
#     though the word "operator" belongs to the equipment group;
#   * a furnace mason builds refractory brickwork - masonry, not HVAC.
_STRUCTURED_TITLE_RULES: List[tuple] = [
    # (pattern, trade, needs_role_hint)
    (r"\bboiler\s*(?:maker|installer|mechanic|setter|fitter|erector|repairer)", "welding", False),
    (r"\b(?:cargo|package|freight|stock|baggage|luggage|material)\s+handler", "laborer", False),
    (r"\bwallpaper", "painting", False),
    (r"\b(?:soldering|brazing|sub\s*arc|arc\s*weld\w*|spot\s*weld\w*|seam\s*weld\w*)", "welding", True),
    (r"\bfurnace\s+mason", "masonry", False),
]

# Welding processes are only decisive when the title names a machine role
# ("soldering machine setter", "sub arc operator"); a plain "soldering" mention
# must not steal a labouring row.
_ROLE_HINTS = ("operator", "tender", "setter", "setup", "machine")


def _structured_title_trade(task_text: str) -> Optional[str]:
    """Return a trade for the compound title families, or None.

    These families are decided by a head noun ("boiler*", "* handler",
    "wallpaper*") that a similarity model cannot see: the surrounding words
    (installer, machine, material) pull it towards HVAC / equipment /
    insulation instead. Deliberately narrow and literal - a rule that fires
    wrongly is worse than a rule that does not exist, so each pattern pins both
    the head noun and its occupational suffix.
    """
    for pattern, trade, needs_role in _STRUCTURED_TITLE_RULES:
        if not re.search(pattern, task_text):
            continue
        if needs_role and not any(hint in task_text for hint in _ROLE_HINTS):
            continue
        return trade
    return None


def _resolve_detected_trades(
    task_text: str,
    detected: set,
    semantic_scores: Dict[str, float],
    trace: Optional[Dict[str, Any]] = None,
) -> set:
    """Resolve ambiguous multi-hit keyword detection, with a Gemini fallback.

    When several trades match task keywords (e.g. "tile bathroom floor with
    ceramic" hits both tiling and flooring), prefer the trade with the highest
    semantic score so we do not fall back to alphabetical order.

    The deterministic pipeline is trusted only when the best candidate scores at
    least ``LLM_TRADE_MIN_SCORE`` AND beats the runner-up by
    ``LLM_TRADE_MIN_GAP``. Below that the wording is genuinely ambiguous, so one
    forced-JSON Gemini verdict is requested for the candidate set. A missing API
    key, a timeout, an unparsable answer or a trade outside the candidate list
    all degrade to the previous rule/semantic result - the LLM can never block
    or break the pipeline. A verdict whose confidence is still below
    ``SKIP_CONFIDENCE_THRESHOLD`` returns an empty set, i.e. the task stays
    unassignable ("skip") instead of being guessed.

    ``trace`` (optional out-parameter) receives the decision metadata
    (source / confidence / llm_used / llm_reason) used for logging.
    """
    candidates = [g for g in detected]
    scores = {g: float(semantic_scores.get(g, 0.0)) for g in candidates}
    ordered = sorted(scores.values(), reverse=True)
    best_score = ordered[0] if ordered else 0.0
    runner_up = ordered[1] if len(ordered) > 1 else 0.0
    gap = best_score - runner_up
    best = max(candidates, key=lambda g: scores[g]) if candidates else None

    def _fill(**kwargs) -> None:
        if trace is not None:
            trace.update(kwargs)

    # A single (or empty) candidate cannot be ambiguous: nothing to choose from.
    if len(detected) <= 1:
        _fill(
            source="rule" if detected else "skip",
            confidence=(best_score if best_score else (0.9 if detected else 0.0)),
            llm_used=False,
            llm_reason=None,
        )
        return detected

    if best_score >= LLM_TRADE_MIN_SCORE and gap >= LLM_TRADE_MIN_GAP:
        _fill(source="rule", confidence=best_score, llm_used=False, llm_reason=None)
        return {best}

    # Ambiguous: ask the LLM once, then decide.
    llm = _llm_trade_decision(task_text, candidates)
    if llm:
        _fill(
            source="llm",
            confidence=llm["confidence"],
            llm_used=True,
            llm_reason=llm.get("reason") or None,
        )
        if llm["confidence"] >= SKIP_CONFIDENCE_THRESHOLD:
            return {llm["trade"]}
        # Low-confidence LLM verdict: do not guess, keep the task unassignable.
        return set()

    # Degraded path (no key / timeout / parse failure): original behaviour, but
    # the reason is carried out so the UI and the report can tell "the rules were
    # enough" apart from "the model was unavailable".
    _fill(
        source="rule",
        confidence=best_score,
        llm_used=False,
        llm_reason=_llm_unavailable_reason(),
    )
    return detected


def _legacy_fine_trade(value: str) -> Optional[str]:
    """Match *value* against the legacy 16-trade keyword table (recognition only).

    Unchanged behaviour of the old ``_worker_trade_group`` minus the level
    collapse, kept separate because the fine grain is what carries the Malay
    installer/operator prefix information.
    """
    if not value:
        return None
    t = value.lower().strip()
    for group, keywords in TRADE_ALIASES.items():
        if t in keywords or t == group:
            return group
    # Bahasa Melayu installer/operator prefixes: strip "pemasang ", "tukang ",
    # "pengendali " and re-match against aliases (e.g. "pemasang jubin" -> tiling).
    for prefix in ("pemasang ", "tukang ", "pengendali "):
        if t.startswith(prefix):
            stripped = t[len(prefix):].strip()
            if stripped:
                for group, keywords in TRADE_ALIASES.items():
                    if stripped in keywords or stripped == group:
                        return group
    return None


def _collapse_to_levels(trades) -> set:
    """Collapse any mix of fine trades / level aliases into the four levels.

    Unknown values are dropped rather than guessed: an empty set means "no trade
    identified", which the callers already handle as "do not auto-assign".
    """
    levels = set()
    for trade in trades or ():
        level = trade_level(trade)
        if level:
            levels.add(level)
    return levels


def _collapse_scores(scores: Dict[str, float]) -> Dict[str, float]:
    """Collapse a fine-trade score map onto the four levels, keeping the max."""
    collapsed: Dict[str, float] = {}
    for trade, score in (scores or {}).items():
        level = trade_level(trade)
        if not level:
            continue
        if score > collapsed.get(level, 0.0):
            collapsed[level] = score
    return collapsed


def _worker_trade_group(trade: str) -> Optional[str]:
    """Map a stored worker trade string to one of the four skill levels.

    Accepts the four levels themselves, their aliases, a legacy fine trade
    ("Carpenter", "tukang paip") and the Malay installer prefixes. Returns None
    when the value cannot be interpreted, so the callers keep their existing
    "unknown trade" behaviour.
    """
    if not trade:
        return None
    level = trade_level(trade)
    if level:
        return level
    # Fall back to the legacy fine table: some of its entries ("tukang kayu",
    # "pemasang jubin") are more specific than the level alias list.
    fine = _legacy_fine_trade(trade)
    if fine:
        return trade_levels.MIGRATION_MAP.get(fine)
    return None


def gemini_enabled() -> bool:
    """True when a Gemini key is present (the SDK is only used for configuration)."""
    return bool(GEMINI_AVAILABLE and GEMINI_API_KEY)


def get_gemini_model():
    if not gemini_enabled():
        return None
    try:
        return genai.GenerativeModel(_ACTIVE_MODEL or GEMINI_MODEL)
    except Exception as exc:
        # Falls back to the rule engine; the reason is logged so a broken SDK or
        # model name does not look like "the AI just answered poorly".
        logger.warning("Gemini model could not be constructed: %s", exc)
        return None


# HTTP codes that mean "this model, right now" rather than "this deployment is
# misconfigured": 429 is the per-model quota, 5xx is transient overload. Both are
# worth spending on the next candidate instead of dropping the LLM layer.
_RETRYABLE_HTTP_CODES = {429, 500, 502, 503, 504}

# A model that just answered 429 has spent its quota for a while; retrying it on
# every request would add a wasted round-trip (and latency) to every AI call, so
# it is moved behind its siblings for a few minutes instead of being dropped.
_MODEL_COOLDOWN_SECONDS = 300
_MODEL_COOLDOWN: Dict[str, float] = {}

# Cap on one rotation pass. Without it, three dead candidates at the 15 s socket
# timeout would turn a single AI request into a 45 s hang; the rule layer could
# have answered in milliseconds.
_LLM_TOTAL_BUDGET_SECONDS = 20.0

# When every candidate fails, the provider is down for us (quota exhausted or
# region-wide 503). Retrying on the next request would add ~10 s to *every* AI
# call while the rule layer could answer instantly, so the LLM layer is skipped
# for this long and the callers honestly report a rule-based answer instead.
_LLM_CIRCUIT_SECONDS = 120
_LLM_CIRCUIT_OPEN_UNTIL = 0.0

# Last failure observed by :func:`_gemini_text` (``None`` after a success). Kept
# so the API can report *why* the AI layer degraded instead of silently claiming
# a rule-based answer came from the model.
_LAST_LLM_ERROR: Optional[Dict[str, Any]] = None


def _record_llm_error(model: Optional[str], code: Optional[int], message: str) -> None:
    global _LAST_LLM_ERROR
    _LAST_LLM_ERROR = {
        "model": model,
        "code": code,
        "message": (message or "")[:300],
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }


def _cool_down(model: str) -> None:
    _MODEL_COOLDOWN[model] = time.monotonic() + _MODEL_COOLDOWN_SECONDS


def _cooling_down(model: str) -> bool:
    return _MODEL_COOLDOWN.get(model, 0.0) > time.monotonic()


def _open_circuit() -> None:
    global _LLM_CIRCUIT_OPEN_UNTIL
    _LLM_CIRCUIT_OPEN_UNTIL = time.monotonic() + _LLM_CIRCUIT_SECONDS


def _circuit_seconds_left() -> float:
    return max(0.0, _LLM_CIRCUIT_OPEN_UNTIL - time.monotonic())


def _error_summary() -> str:
    if not _LAST_LLM_ERROR:
        return "unknown error"
    code = _LAST_LLM_ERROR.get("code")
    if code:
        return f"HTTP {code}"
    return (_LAST_LLM_ERROR.get("message") or "error")[:120]


def _llm_unavailable_reason() -> str:
    """One line explaining why the LLM layer was not consulted.

    Callers only reach this after an ambiguous task, i.e. when the model *should*
    have been asked. Reporting the reason keeps the degradation honest instead of
    making a rule-based answer look like a model verdict.
    """
    if not gemini_enabled():
        return "Gemini API key not configured - rule-based verdict kept"
    if _circuit_seconds_left() > 0:
        return f"Gemini temporarily unavailable ({_error_summary()}) - rule-based verdict kept"
    if _LAST_LLM_ERROR:
        return f"Gemini call failed ({_error_summary()}) - rule-based verdict kept"
    return "Gemini returned no usable verdict - rule-based verdict kept"


def llm_status() -> Dict[str, Any]:
    """Snapshot of the LLM layer, safe to expose over HTTP (no key material)."""
    now = time.monotonic()
    return {
        "enabled": gemini_enabled(),
        "preferred_model": GEMINI_MODEL,
        "active_model": _ACTIVE_MODEL,
        "candidates": [m for m in GEMINI_MODEL_CANDIDATES if m not in _RETIRED_MODELS],
        "retired_models": sorted(_RETIRED_MODELS),
        "cooldown": {
            model: round(until - now, 1)
            for model, until in _MODEL_COOLDOWN.items()
            if until > now
        },
        "circuit": {
            "open": _circuit_seconds_left() > 0,
            "seconds_left": round(_circuit_seconds_left(), 1),
        },
        "budget": {
            "calls_left": _LLM_BUDGET.get("calls_left"),
            "deadline": _LLM_BUDGET.get("deadline"),
        },
        "last_error": dict(_LAST_LLM_ERROR) if _LAST_LLM_ERROR else None,
    }


_THINKING_FREE_HINTS = ("lite", "-tts", "image", "embedding", "nano-banana", "omni")


def _supports_thinking(model: str) -> bool:
    """Whether ``thinkingConfig`` may be sent to this model.

    Only the full Gemini 3 flash/pro ids accept it; the lite and image variants
    answer 400 "Unknown name thinking_config". Sending it blindly is what made a
    free-tier key look broken: the only ids with quota (the lite ones) were
    rejected before they could answer.
    """
    name = (model or "").lower()
    return not any(hint in name for hint in _THINKING_FREE_HINTS)


def _gemini_request(
    model: str,
    prompt: str,
    *,
    timeout: float,
    max_output_tokens: int,
    temperature: float,
) -> str:
    """One blocking generateContent call over the REST API.

    The official SDK pinned in requirements.txt (google-generativeai 0.8.3)
    predates Gemini 3 and rejects ``thinking_config`` with a ValueError, so the
    REST endpoint is called directly: it is the only way to turn thinking off and
    to set a hard per-call deadline.
    """
    url = (
        "https://generativelanguage.googleapis.com/v1beta/models/"
        f"{model}:generateContent?key={GEMINI_API_KEY}"
    )
    generation_config: Dict[str, Any] = {
        "maxOutputTokens": int(max_output_tokens),
        "temperature": float(temperature),
    }
    if GEMINI_THINKING_BUDGET >= 0 and _supports_thinking(model):
        generation_config["thinkingConfig"] = {"thinkingBudget": GEMINI_THINKING_BUDGET}
    body = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": generation_config,
    }
    request = urllib.request.Request(
        url,
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        payload = json.loads(response.read().decode("utf-8", "ignore"))
    candidates = payload.get("candidates") or []
    if not candidates:
        return ""
    parts = candidates[0].get("content", {}).get("parts") or []
    return "".join(str(part.get("text") or "") for part in parts)


def _gemini_text(
    prompt: str,
    *,
    timeout: float = GEMINI_TIMEOUT_SECONDS,
    max_output_tokens: int = 1024,
    temperature: float = 0.2,
) -> Optional[str]:
    """Generate text, rotating to the next model when one has been retired.

    Returns ``None`` on any failure (no key, timeout, unparsable envelope), which
    is what every caller already treats as "keep the rule-based result".
    """
    global _ACTIVE_MODEL
    global _LAST_LLM_ERROR
    if not gemini_enabled():
        return None
    if _circuit_seconds_left() > 0:
        # Provider is known to be down for us: fail fast so the caller falls back
        # to the rule layer in milliseconds instead of after a 20 s rotation.
        return None
    if not _llm_budget_allows():
        return None

    ordered = []
    if _ACTIVE_MODEL and _ACTIVE_MODEL not in _RETIRED_MODELS:
        ordered.append(_ACTIVE_MODEL)
    for name in GEMINI_MODEL_CANDIDATES:
        if name not in ordered and name not in _RETIRED_MODELS:
            ordered.append(name)
    # Models that just hit their quota go last, keeping their relative order.
    ordered.sort(key=_cooling_down)

    deadline = time.monotonic() + _LLM_TOTAL_BUDGET_SECONDS
    for model in ordered:
        remaining = deadline - time.monotonic()
        if remaining <= 1.0:
            _record_llm_error(model, None, "LLM rotation budget exhausted")
            logger.warning("Gemini rotation budget exhausted before trying %s", model)
            break
        try:
            text = _gemini_request(
                model,
                prompt,
                timeout=min(timeout, remaining),
                max_output_tokens=max_output_tokens,
                temperature=temperature,
            )
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                # 404 = the id is gone or not enabled for this key: retire it and
                # try the next candidate instead of degrading the feature.
                _RETIRED_MODELS.add(model)
                logger.warning("Gemini model %s rejected (%s), rotating", model, exc.code)
                continue
            _record_llm_error(model, exc.code, str(exc.reason or ""))
            if exc.code == 429:
                _cool_down(model)
            if exc.code in _RETRYABLE_HTTP_CODES or exc.code == 400:
                # 429 = this model's quota, 5xx = transient overload, 400 = the
                # request body is not valid *for this model* (e.g. thinkingConfig
                # on a lite id). None of those mean the model is gone, so rotate
                # instead of giving up or retiring it.
                logger.warning(
                    "Gemini model %s HTTP %s (%s), trying next candidate",
                    model,
                    exc.code,
                    exc.reason,
                )
                continue
            logger.warning("Gemini model %s HTTP %s", model, exc.code)
            return None
        except Exception as exc:  # timeout / connection reset / bad JSON
            # A timeout says nothing about the *other* models: rotate as well,
            # otherwise one slow candidate silently disables the whole LLM layer.
            _record_llm_error(model, None, str(exc))
            logger.warning("Gemini model %s failed (%s), trying next candidate", model, exc)
            continue
        _ACTIVE_MODEL = model
        _LAST_LLM_ERROR = None  # a success means the layer is healthy again
        return text

    # Every live candidate failed: stop paying the rotation latency on each call.
    _open_circuit()
    if _LAST_LLM_ERROR is None:
        _record_llm_error(None, None, "all Gemini candidates unavailable")
    return None


# ──────────────────────────────────────────────────────────────
#  AI decision logging (data loop for later hold-out evaluation)
# ──────────────────────────────────────────────────────────────

def _json_field(value: Any) -> Optional[str]:
    """Serialise a small structure for a TEXT column; None when empty."""
    if value is None:
        return None
    try:
        return json.dumps(value, ensure_ascii=False, sort_keys=True)
    except Exception:
        return None


def record_ai_decision(
    db,
    *,
    stage: str = "trade_resolution",
    task_id: Optional[int] = None,
    project_id: Optional[int] = None,
    task_text: str = "",
    rule_trades: Any = None,
    semantic_scores: Any = None,
    final_trade: Optional[str] = None,
    source: str = "rule",
    confidence: Optional[float] = None,
    elapsed_ms: Optional[int] = None,
    llm_used: bool = False,
    llm_reason: Optional[str] = None,
    skip_reason: Optional[str] = None,
) -> Optional["AIDecisionLog"]:
    """Append one audit row; never raise into the caller.

    The log is the raw material for the future evaluation set, so it must be
    written on every decision - but it is observability only: if the insert
    fails (missing table on an old DB, disk error, ...) the assignment pipeline
    still has to complete. A SAVEPOINT keeps a failed insert from poisoning the
    session that the caller is still using for task writes.
    """
    if db is None:
        return None
    row = AIDecisionLog(
        stage=stage,
        task_id=task_id,
        project_id=project_id,
        task_text=(task_text or "")[:2000] or None,
        rule_trades=_json_field(sorted(rule_trades) if isinstance(rule_trades, (set, list, tuple)) else rule_trades),
        semantic_scores=_json_field(
            {k: round(float(v), 4) for k, v in semantic_scores.items()}
            if isinstance(semantic_scores, dict) else semantic_scores
        ),
        final_trade=final_trade,
        source=source,
        confidence=(round(float(confidence), 4) if confidence is not None else None),
        elapsed_ms=elapsed_ms,
        llm_used=bool(llm_used),
        llm_reason=(llm_reason or None),
        skip_reason=skip_reason,
        was_overridden=False,
    )
    try:
        with db.begin_nested():
            db.add(row)
    except Exception:
        return None
    return row


def mark_decision_overridden(db, task_id: int, override_trade: Optional[str]) -> int:
    """Back-fill ``was_overridden`` when a manager hand-edits a task's trade.

    Only the newest ``auto_assign``/``trade_resolution`` row of that task is
    flagged: it is the prediction the manager actually reacted to. Returns
    the number of rows updated (0 when no AI decision existed).
    """
    if db is None or task_id is None:
        return 0
    try:
        row = (
            db.query(AIDecisionLog)
            .filter(AIDecisionLog.task_id == task_id)
            .order_by(AIDecisionLog.log_id.desc())
            .first()
        )
        if row is None:
            return 0
        row.was_overridden = True
        row.override_trade = (override_trade or None)
        db.flush()
        return 1
    except Exception:
        return 0


def _llm_trade_decision(task_text: str, candidates: List[str]) -> Optional[Dict[str, Any]]:
    """Ask Gemini for a single forced-JSON trade verdict.

    Returns ``{"trade", "confidence", "reason"}`` or ``None`` when the model is
    unavailable, the call fails/times out, or the payload cannot be parsed. The
    caller treats ``None`` as "keep the rule-based result", so a degraded model
    never changes behaviour.
    """
    model = get_gemini_model()
    if not model or not candidates:
        return None
    prompt = TRADE_DECISION_PROMPT.format(
        task_text=(task_text or "")[:1500],
        candidates=", ".join(sorted(candidates)),
    )
    try:
        text = _gemini_text(
            prompt,
            timeout=LLM_TRADE_TIMEOUT_SECONDS,
            max_output_tokens=256,
            temperature=0.0,
        )
        parsed = _extract_json(text or "")
    except Exception:
        return None
    if not isinstance(parsed, dict):
        return None

    raw_trade = str(parsed.get("trade") or "").strip().lower()
    trade = next((c for c in sorted(candidates) if c.lower() == raw_trade), None)
    if trade is None:
        return None
    try:
        confidence = float(parsed.get("confidence"))
    except (TypeError, ValueError):
        return None
    return {
        "trade": trade,
        "confidence": max(0.0, min(1.0, confidence)),
        "reason": str(parsed.get("reason") or "")[:500],
    }


def resolve_trade_decision(task_text: str, explicit_trade: str = "") -> Dict[str, Any]:
    """Resolve the required trade for a task text using the production pipeline.

    Order:
      1. explicit trade picked by the user (dropdown) wins outright;
      2. supervised classifier ``_classifier_trade_decision`` (dataset labels,
         keyword hits used as a prior) - this is what fixes the structural
         failures the keyword + centroid layers could not express;
      3. when the classifier is unavailable, OR when it abstains (lowest
         confidence) while keywords did fire: ``_detect_trade_groups`` +
         ``_resolve_detected_trades`` arbitration (semantic scores, optional
         Gemini fallback when configured);
      4. semantic supplement only when keywords found nothing AND the model has a
         clear winner (best >= 0.6 and gap >= 0.15 from runner-up).

    Extracted so the offline holdout evaluation in
    ``scripts/eval_holdout.py`` exercises exactly the same code path instead of a
    copy that can silently drift from production.
    """
    trace: Dict[str, Any] = {}
    # Callers are expected to lowercase, but the keyword layer is a plain
    # substring test: "Plumb the bathrooms" would silently miss "plumb" if any
    # caller forgot. Normalise here so the contract cannot be broken by accident.
    task_text = (task_text or "").lower()
    keyword_trades: set = set()
    raw_semantic_scores: Dict[str, float] = {}
    classifier_scores: Dict[str, float] = {}

    explicit = (explicit_trade or "").strip().lower()
    explicit_group = _worker_trade_group(explicit) if explicit else None
    if explicit_group:
        detected_trades = {explicit_group}
        semantic_scores: Dict[str, float] = {explicit_group: 1.0}
        trade_source = "explicit"
        trace = {"source": "rule", "confidence": 1.0, "llm_used": False, "llm_reason": None}
    else:
        keyword_trades = _detect_trade_groups(task_text)
        # Compound-title families first (boilermaker / * handler / wallpaper /
        # soldering-machine operator): the deciding token is the head noun, which
        # no similarity model can weigh against the surrounding words.
        structured = _structured_title_trade(task_text) if _STRUCTURED_RULES else None
        classified = None
        if structured:
            detected_trades = {structured}
            semantic_scores = {structured: 1.0}
            trade_source = "title-rule"
            trace = {"source": "rule", "confidence": 0.95, "llm_used": False,
                     "llm_reason": None, "rule": structured}
        else:
            # Classifier next: it is the only layer trained on the row labels, and
            # it is where the plasterer / material-handler / machine-operator
            # families are resolved. ``None`` = no artefact -> legacy path.
            classified = _classifier_trade_decision(task_text, keyword_trades, trace=trace)
            if classified is not None:
                detected_trades = classified
                classifier_scores = _classifier_trade_scores(task_text)
                semantic_scores = raw_semantic_scores = classifier_scores
                trade_source = "classifier"
                # A single classifier label *below* the confidence floor is a
                # guess, not a verdict: "handle the thing we discussed" came back
                # as equipment @0.40 and was reported as a rule decision, which is
                # exactly the "AI says it is smart but does something dumb" case.
                # Spend one arbitration call on the full trade list instead of
                # accepting a 40 % guess, and keep the label when the model is
                # unavailable.
                if detected_trades and len(detected_trades) == 1:
                    best_cls = max(
                        (classifier_scores.get(g, 0.0) for g in detected_trades), default=0.0
                    )
                    if best_cls < LLM_TRADE_MIN_SCORE:
                        llm = _llm_trade_decision(task_text, sorted(TRADE_LEVELS))
                        if llm:
                            detected_trades = (
                                {llm["trade"]}
                                if llm["confidence"] >= SKIP_CONFIDENCE_THRESHOLD
                                else set()
                            )
                            semantic_scores = raw_semantic_scores = {
                                canonical: 1.0 for canonical in detected_trades
                            }
                            trade_source = "llm"
                            trace = {
                                "source": "llm",
                                "confidence": llm["confidence"],
                                "llm_used": True,
                                "llm_reason": llm.get("reason") or None,
                            }
                # The classifier refused to guess, but the hand-checked keyword
                # layer saw something: let the arbitration (keyword scores +
                # optional LLM) take over rather than dropping the task.
                if not detected_trades and keyword_trades:
                    detected_trades = _resolve_detected_trades(
                        task_text, keyword_trades, dict(_semantic_trade_scores(task_text)),
                        trace=trace,
                    )
                    trade_source = "semantic"
            else:
                raw_semantic_scores = _semantic_trade_scores(task_text)
                semantic_scores = raw_semantic_scores
                detected_trades = _resolve_detected_trades(
                    task_text, keyword_trades, semantic_scores, trace=trace
                )
                trade_source = "semantic"
        if not detected_trades and trace.get("source") != "llm":
            if semantic_scores:
                best_trade, best_score = max(semantic_scores.items(), key=lambda x: x[1])
                sorted_scores = sorted(semantic_scores.values(), reverse=True)
                gap = best_score - (sorted_scores[1] if len(sorted_scores) > 1 else 0.0)
                if best_score >= 0.6 and gap >= 0.15:
                    detected_trades = {best_trade}
                    trace = {"source": "semantic", "confidence": best_score,
                             "llm_used": False, "llm_reason": None}
        elif detected_trades:
            semantic_scores = {canonical: 1.0 for canonical in detected_trades}

    # ── Collapse the fine-grained verdict onto the four stored levels ──
    # The detection layers above deliberately work at the fine grain (that is
    # where the semantic signal is), but everything downstream -- auto-assign
    # scoring, ``task.trade``, AIDecisionLog -- must agree with the database, which
    # only accepts the four levels. Collapsing here keeps one exit point.
    detected_trades = _collapse_to_levels(detected_trades)
    semantic_scores = _collapse_scores(semantic_scores)
    raw_semantic_scores = _collapse_scores(raw_semantic_scores)
    keyword_trades = _collapse_to_levels(keyword_trades)
    classifier_scores = _collapse_scores(classifier_scores)

    if explicit_group:
        confidence = 1.0
    elif detected_trades:
        confidence = float(trace.get("confidence") or 0.0)
        if confidence <= 0.0:
            confidence = max((raw_semantic_scores.get(g, 0.0) for g in detected_trades), default=0.0)
        if confidence <= 0.0:
            # No semantic model available: a single unambiguous keyword hit is
            # strong evidence, several competing hits are not.
            confidence = 0.9 if len(detected_trades) == 1 else 0.6
    else:
        confidence = 0.0

    low_confidence = explicit_group is None and not detected_trades
    if low_confidence:
        trace.setdefault("source", "skip")
        trace["confidence"] = 0.0

    return {
        "detected_trades": detected_trades,
        "semantic_scores": semantic_scores,
        "raw_semantic_scores": raw_semantic_scores,
        "keyword_trades": keyword_trades,
        "classifier_scores": classifier_scores,
        "trace": trace,
        "confidence": confidence,
        "low_confidence": low_confidence,
        "explicit_group": explicit_group,
        "trade_source": trade_source,
    }


def analyze_task(
    db,
    task_info: Dict[str, Any],
    project_id: int,
    same_project_only: bool = False,
    log_decision: bool = True,
    allowed_project_ids: Optional[List[int]] = None,
) -> Dict[str, Any]:
    started = time.perf_counter()
    if same_project_only:
        workers = get_project_workers(db, project_id)
    else:
        worker_query = db.query(Worker)
        # A manager may deliberately search across their own projects, but
        # must never receive another manager's worker profiles in an AI
        # suggestion.  ``None`` keeps this service function usable by offline
        # maintenance scripts; every HTTP route supplies its allowed scope.
        if allowed_project_ids is not None:
            allowed_ids = {int(pid) for pid in allowed_project_ids}
            if not allowed_ids:
                workers = []
            else:
                workers = worker_query.filter(Worker.project_id.in_(allowed_ids)).all()
        else:
            workers = worker_query.all()
    project = db.query(Project).filter(Project.project_id == project_id).first()

    task_name = task_info.get("task_name", "")
    description = task_info.get("description", "")
    required_specialty = normalise_specialty(task_info.get("required_specialty"))
    task_text = f"{task_name} {description}".lower()

    # Trade resolution (explicit trade > keyword detection > arbitration > semantic
    # supplement). Extracted into resolve_trade_decision() so the offline holdout
    # evaluation runs the exact same pipeline; see its docstring for the order.
    decision = resolve_trade_decision(task_text, task_info.get("trade") or "")
    detected_trades = decision["detected_trades"]
    semantic_scores = decision["semantic_scores"]
    raw_semantic_scores = decision["raw_semantic_scores"]
    keyword_trades = decision["keyword_trades"]
    trace = decision["trace"]
    confidence = decision["confidence"]
    low_confidence = decision["low_confidence"]
    explicit_group = decision["explicit_group"]
    trade_source = decision["trade_source"]


    suggested_workers = []
    matched_any = False
    for worker in workers:
        score = 50
        reasons = []

        wgroup = _worker_trade_group(worker.trade)
        worker_specialties = normalise_specialties(worker.specialties)
        if wgroup in detected_trades:
            strength = semantic_scores.get(wgroup, 0.5)
            score += int(20 + 30 * strength)
            matched_any = True
            reasons.append("Trade semantic match: {} (confidence {:.0%})".format(worker.trade, strength))
        elif wgroup:
            score -= 15
            reasons.append("Trade does not match task requirement: {}".format(worker.trade))
        elif worker.trade:
            score += 5
            reasons.append("Available trade: {}".format(worker.trade))

        if required_specialty:
            if required_specialty in worker_specialties:
                score += 40
                reasons.append("Required specialty match: {}".format(required_specialty))
            else:
                score -= 45
                reasons.append("Missing required specialty: {}".format(required_specialty))

        attendance_today = db.query(AttendanceLog).filter(
            AttendanceLog.worker_id == worker.worker_id,
            AttendanceLog.check_in_time >= date.today()
        ).first()

        if attendance_today and attendance_today.status in ("checked_in", "checked_out"):
            score += 15
            reasons.append("Already checked in today")

        if worker.has_safety_training:
            score += 3
            reasons.append("Safety training completed")
        if worker.is_safety_officer:
            score += 2
            reasons.append("Is a safety officer")

        suggested_workers.append({
            "worker_id": worker.worker_id,
            "name": worker.name,
            "trade": worker.trade or "General",
            "score": min(score, 100),
            "reasons": reasons,
            "available_today": attendance_today is not None
        })

    suggested_workers.sort(key=lambda x: x["score"], reverse=True)

    priority = "medium"
    task_text_low = task_text
    if any(keyword in task_text_low for keyword in ["安全", "紧急", "critical", "urgent", "foundation", "结构"]):
        priority = "high"
    elif any(keyword in task_text_low for keyword in ["清洁", "整理", "cleaning"]):
        priority = "low"

    # Dataset-informed duration estimate: standard duration of detected levels.
    if detected_trades:
        est_days = max(level_duration(g, 1.5) for g in detected_trades)
        duration_estimate = "Based on industry standard man-hours for task type ({}), estimated {:.0f}-{:.0f} days".format(
            "/".join(sorted(detected_trades)), max(1, est_days - 0.5), est_days + 1
        )
    else:
        duration_estimate = "Based on task complexity, estimated 1-3 days"

    if low_confidence:
        notice = (
            "Task title/description is too vague to identify a required trade "
            "(e.g. test). Edit the task with a specific title/description or "
            "select an explicit trade — no worker will be auto-assigned."
        )
    elif not matched_any and detected_trades:
        notice = "No workers match the required trade ({}), showing alternative candidates".format(
            "/".join(sorted(detected_trades))
        )
    else:
        notice = ""

    source = str(trace.get("source") or ("rule" if explicit_group else "semantic"))
    if low_confidence:
        source = "skip"
        confidence = 0.0
    elapsed_ms = int((time.perf_counter() - started) * 1000)

    if log_decision:
        record_ai_decision(
            db,
            stage="trade_resolution",
            task_id=task_info.get("task_id"),
            project_id=project_id,
            task_text=task_text,
            rule_trades=sorted(keyword_trades) if keyword_trades else None,
            semantic_scores=raw_semantic_scores or None,
            final_trade=(sorted(detected_trades)[0] if detected_trades else None),
            source=source,
            confidence=confidence,
            elapsed_ms=elapsed_ms,
            llm_used=bool(trace.get("llm_used")),
            llm_reason=trace.get("llm_reason"),
            skip_reason=("no trade identified from task text" if low_confidence else None),
        )

    return {
        "suggested_workers": suggested_workers[:5],
        "estimated_duration": duration_estimate,
        "priority_suggestion": priority,
        "safety_notes": "Please ensure construction workers wear the necessary safety protective equipment and follow on-site safety regulations.",
        "matched_trades": sorted(detected_trades),
        "trade_source": trade_source,
        "semantic_used": bool(semantic_scores),
        "notice": notice,
        "low_confidence": low_confidence,
        "assignable": not low_confidence,
        # Decision metadata (consumed by auto-assign logging; harmless elsewhere).
        "confidence": confidence,
        "decision_source": source,
        "llm_used": bool(trace.get("llm_used")),
        "llm_reason": trace.get("llm_reason"),
        "elapsed_ms": elapsed_ms,
        "keyword_trades": sorted(keyword_trades),
        "semantic_scores": {k: round(float(v), 4) for k, v in (semantic_scores or {}).items()},
    }


def _worker_metrics(db, worker: Worker) -> Dict[str, Any]:
    today = date.today()
    since_7 = datetime.combine(today - timedelta(days=7), datetime.min.time())
    since_30 = datetime.combine(today - timedelta(days=30), datetime.min.time())

    att = db.query(AttendanceLog).filter(
        AttendanceLog.worker_id == worker.worker_id,
        AttendanceLog.check_in_time >= since_7
    ).all()

    present_days = set()
    for a in att:
        try:
            present_days.add(a.check_in_time.date())
        except Exception as exc:
            # A row with an unusable check-in timestamp is skipped rather than
            # failing the whole prediction; recorded at debug level.
            logger.debug("Skipping attendance row with bad timestamp: %s", exc)

    tasks = db.query(Task).filter(Task.assigned_worker_id == worker.worker_id).all()
    active_tasks = [t for t in tasks if not is_terminal_task_status(t.status)]
    completed_30 = 0
    overdue_active = 0
    for t in tasks:
        if is_terminal_task_status(t.status):
            completed_30 += 1
        else:
            if t.due_date and t.due_date < today:
                overdue_active += 1

    attended_recent = db.query(AttendanceLog).filter(
        AttendanceLog.worker_id == worker.worker_id,
        AttendanceLog.check_in_time >= since_30,
        AttendanceLog.status.in_(("checked_in", "checked_out"))
    ).count()

    return {
        "worker_id": worker.worker_id,
        "name": worker.name,
        "trade": worker.trade or "General",
        "active_task_count": len(active_tasks),
        "overdue_active_task_count": overdue_active,
        "present_days_last_7": len(present_days),
        "attendance_logs_last_30": attended_recent,
        "has_safety_training": bool(worker.has_safety_training),
        "is_safety_officer": bool(worker.is_safety_officer),
    }


def _extract_json(text: str) -> Optional[Any]:
    if not text:
        return None
    try:
        return json.loads(text)
    except Exception:
        pass
    m = re.search(r"(\{[\s\S]*\}|\[[\s\S]*\])", text)
    if not m:
        return None
    try:
        return json.loads(m.group(1))
    except Exception:
        return None


def _copy_decision_meta(target: Dict[str, Any], source: Dict[str, Any]) -> None:
    """Copy trade-decision metadata onto a Gemini-shaped recommendation payload.

    ``recommend_workers_for_task`` may return the model's own dict; the decision
    provenance (and the guard flags) must survive that path or auto-assign would
    log an empty decision and could bypass the low-confidence guard.
    """
    for key in ("low_confidence", "assignable", "matched_trades", "confidence",
                "decision_source", "llm_used", "llm_reason", "elapsed_ms",
                "keyword_trades", "semantic_scores"):
        if key in source:
            target[key] = source[key]


def recommend_workers_for_task(
    db,
    task_info: Dict[str, Any],
    project_id: int,
    top_k: int = 5,
    same_project_only: bool = False,
    log_decision: bool = True,
    allowed_project_ids: Optional[List[int]] = None,
) -> Dict[str, Any]:
    if same_project_only:
        workers = get_project_workers(db, project_id)
    else:
        worker_query = db.query(Worker)
        if allowed_project_ids is not None:
            allowed_ids = {int(pid) for pid in allowed_project_ids}
            workers = (
                worker_query.filter(Worker.project_id.in_(allowed_ids)).all()
                if allowed_ids else []
            )
        else:
            workers = worker_query.all()
    task_name = task_info.get("task_name", "")
    description = task_info.get("description", "")

    model = get_gemini_model()
    if model:
        profiles = [_worker_metrics(db, w) for w in workers]
        prompt = {
            "task": {"task_name": task_name, "description": description, "project_id": project_id},
            "workers": profiles,
            "output_format": {
                "suggested_workers": [
                    {
                        "worker_id": 0,
                        "name": "",
                        "trade": "",
                        "score": 0,
                        "reasons": [""],
                        "available_today": False
                    }
                ]
            }
        }
        try:
            text = _gemini_text(
                "Based on the following JSON input, recommend the most suitable workers for this task (up to {}). Output JSON only, no extra text.\n\n{}".format(
                    top_k, json.dumps(prompt, ensure_ascii=False)
                ),
                max_output_tokens=1024,
                temperature=0.2,
            )
            parsed = _extract_json(text or "")
            base_for_trades = analyze_task(
                db, task_info, project_id,
                same_project_only=same_project_only,
                log_decision=log_decision,
                allowed_project_ids=allowed_project_ids,
            )
            if isinstance(parsed, dict) and isinstance(parsed.get("suggested_workers"), list):
                out = parsed
                out["suggested_workers"] = out["suggested_workers"][:top_k]
                out["semantic_used"] = True
                out["matched_trades"] = base_for_trades.get("matched_trades") or []
                out["low_confidence"] = base_for_trades.get("low_confidence", False)
                out["assignable"] = base_for_trades.get("assignable", True)
                _copy_decision_meta(out, base_for_trades)
                return out
            if isinstance(parsed, list):
                out = {"suggested_workers": parsed[:top_k], "semantic_used": True,
                       "matched_trades": base_for_trades.get("matched_trades") or [],
                       "low_confidence": base_for_trades.get("low_confidence", False),
                       "assignable": base_for_trades.get("assignable", True)}
                _copy_decision_meta(out, base_for_trades)
                return out
        except Exception as exc:
            # Any problem in the semantic path degrades to the rule engine below.
            logger.warning("Semantic worker matching failed, using rules: %s", exc)

    base = analyze_task(
        db, task_info, project_id,
        same_project_only=same_project_only,
        log_decision=log_decision,
        allowed_project_ids=allowed_project_ids,
    )
    base["suggested_workers"] = (base.get("suggested_workers") or [])[:top_k]
    return base


def auto_assign_tasks(
    db,
    project_id: Optional[int] = None,
    task_ids: Optional[List[int]] = None,
    dry_run: bool = True,
    top_k: int = 3,
    same_project_only: bool = True,
    allowed_project_ids: Optional[List[int]] = None,
    actor_id: Optional[int] = None,
    actor_name: Optional[str] = None,
) -> Dict[str, Any]:
    """Run a batch auto-assignment with a bounded Gemini budget.

    The budget is process-global, so it must be released even when the batch
    raises: a leaked exhausted budget made every later LLM call in the same
    worker silently degrade to the local matcher (and broke later tests).
    """
    start_llm_budget(
        int(os.getenv("AUTO_ASSIGN_LLM_CALLS", "4")),
        float(os.getenv("AUTO_ASSIGN_LLM_SECONDS", "25")),
    )
    try:
        return _auto_assign_tasks_impl(
            db,
            project_id=project_id,
            task_ids=task_ids,
            dry_run=dry_run,
            top_k=top_k,
            same_project_only=same_project_only,
            allowed_project_ids=allowed_project_ids,
            actor_id=actor_id, actor_name=actor_name,
        )
    finally:
        clear_llm_budget()


def _auto_assign_tasks_impl(
    db,
    project_id: Optional[int] = None,
    task_ids: Optional[List[int]] = None,
    dry_run: bool = True,
    top_k: int = 3,
    same_project_only: bool = True,
    allowed_project_ids: Optional[List[int]] = None,
    actor_id: Optional[int] = None,
    actor_name: Optional[str] = None,
) -> Dict[str, Any]:
    q = db.query(Task)
    if project_id is not None:
        q = q.filter(Task.project_id == project_id)
    if task_ids:
        q = q.filter(Task.task_id.in_(task_ids))
    if allowed_project_ids is not None:
        allowed_ids = {int(pid) for pid in allowed_project_ids}
        if not allowed_ids:
            return {"project_id": project_id, "dry_run": dry_run, "assignments": []}
        q = q.filter(Task.project_id.in_(allowed_ids))
    q = q.filter(~Task.status.in_(TERMINAL_TASK_STATUSES))
    if not dry_run:
        # Serialize with manual edits and photo-responsibility changes so a
        # stale auto-assign cannot overwrite a crew selected concurrently.
        q = q.with_for_update()
    tasks = q.order_by(Task.due_date.is_(None), Task.due_date.asc(), Task.task_id.asc()).all()

    # A task normally stays within its project.  Cross-project matching remains
    # available only when a manager explicitly turns off this safety guard.
    if same_project_only and project_id is not None:
        workers = get_project_workers(db, project_id)
    else:
        worker_query = db.query(Worker)
        if allowed_project_ids is not None:
            workers = worker_query.filter(Worker.project_id.in_(allowed_ids)).all()
        else:
            workers = worker_query.all()
    assignments = []
    preview_loads = defaultdict(int)
    preview_project_loads = defaultdict(int)
    for t in tasks:
        task_started = time.perf_counter()
        required_count = t.required_workers if t.required_workers is not None else max(1, top_k)
        strict_crew = t.required_workers is not None
        project = db.get(Project, t.project_id)
        candidates = (get_manager_workers(db, project.manager_id)
                      if strict_crew and project and project.manager_id else
                      [w for w in workers if worker_in_project(db, w, t.project_id)] if strict_crew else workers)
        candidate_ids = {w.worker_id for w in candidates}
        inferred_specialty, specialty_error = (None, None)
        if strict_crew:
            if not isinstance(required_count, int) or not 1 <= required_count <= 20:
                specialty_error = "Edit the task and choose a worker count between 1 and 20."
            else:
                inferred_specialty, specialty_error = resolve_assignment_specialty(
                    t.task_name, t.description or "", t.required_specialty, t.trade)
        task_info = {
            "task_id": t.task_id,
            "task_name": t.task_name,
            "description": t.description or "",
            "trade": t.trade or "",
            "required_specialty": inferred_specialty or t.required_specialty or "",
        }
        # ``log_decision=False``: auto-assign writes its own single row per task
        # (stage="auto_assign") that also carries the final assignment outcome,
        # so one evaluation sample == one row.
        if strict_crew:
            # Keep the full eligible pool, including crews larger than five,
            # and never rely on an LLM to validate skill or project scope.
            requested_level = effective_assignment_level(t.trade, t.required_specialty, inferred_specialty)
            if t.trade and not trade_levels.trade_level(t.trade):
                specialty_error = specialty_error or "Choose a valid required skill level."
            workloads = worker_active_workloads(db, candidates, project.manager_id if project else None,
                                                t.project_id, t.task_id)
            for wid, info in workloads.items():
                if dry_run:
                    info["active_task_count"] += preview_loads[wid]
                    info["other_project_task_count"] += preview_loads[wid] - preview_project_loads[(wid, t.project_id)]
            eligible = [w for w in candidates if assignment_worker_matches(w, requested_level, inferred_specialty)]
            skill_count = sum(1 for w in candidates if level_rank(w.trade) > 0 and
                              level_rank(w.trade) >= level_rank(requested_level))
            ranked = sorted(eligible, key=lambda w: assignment_worker_sort_key(
                w, requested_level, inferred_specialty, workloads[w.worker_id]["active_task_count"]))
            diagnostics = {"required_count": required_count, "skill_eligible_count": skill_count,
                           "eligible_count": len(eligible), "detected_specialty": inferred_specialty,
                           "specialty_source": ("task_text" if t.required_specialty == "none" else "selected") if inferred_specialty else None}
            rec = {
                "suggested_workers": [{"worker_id": w.worker_id, "name": w.name,
                                       "trade": w.trade, "score": 100 if _worker_trade_group(w.trade) == requested_level else 80,
                                       "matched_specialty": inferred_specialty if inferred_specialty in normalise_specialties(w.specialties) else None,
                                       "reason": (f"Specialty match: {inferred_specialty}" if inferred_specialty and inferred_specialty in normalise_specialties(w.specialties)
                                                  else "Support worker; specialty not recorded" if inferred_specialty
                                                  else "Skill level matches the task"),
                                       **workloads[w.worker_id]}
                                      for w in ranked],
                "matched_trades": [requested_level] if requested_level else [],
                "decision_source": "rule", "confidence": None,
                "llm_used": False, "low_confidence": bool(t.trade and not requested_level),
            }
        else:
            diagnostics = {}
            rec = recommend_workers_for_task(
                db, task_info, project_id, top_k=max(1, required_count),
                same_project_only=same_project_only, log_decision=False,
                allowed_project_ids=allowed_project_ids,
            )
        suggested = rec.get("suggested_workers") or []
        matched_trades = set(rec.get("matched_trades") or [])
        # Verdict metadata repeated on every item (assigned *and* skipped): the
        # client renders "how was this decided" instead of an unexplained name.
        decision_meta = {
            "trade": (sorted(matched_trades)[0] if matched_trades else (t.trade or None)),
            "decision_source": str(
                rec.get("decision_source")
                or ("skip" if rec.get("low_confidence") else "rule")
            ),
            "confidence": (None if strict_crew else round(float(rec.get("confidence") or 0.0), 3)),
            "llm_used": bool(rec.get("llm_used")),
            "llm_reason": rec.get("llm_reason"),
        }

        def _log(task=t, rec=rec, started=task_started, source=None, skip_reason=None,
                 chosen_ids=None, matched=None):
            """Write one auto_assign audit row for this task (best effort).

            Dry runs are pure previews and must not touch the audit table, so
            the row is only written when ``dry_run`` is False.
            """
            if dry_run:
                return
            trades = matched if matched is not None else set(rec.get("matched_trades") or [])
            if skip_reason and not trades and rec.get("low_confidence"):
                decided_source = "skip"
            else:
                decided_source = source or str(rec.get("decision_source") or "rule")
            record_ai_decision(
                db,
                stage="auto_assign",
                task_id=t.task_id,
                project_id=t.project_id,
                task_text=f"{t.task_name} {t.description or ''}".strip(),
                rule_trades=(rec.get("keyword_trades") or None),
                semantic_scores=(rec.get("semantic_scores") or None),
                final_trade=(sorted(trades)[0] if trades else None),
                source=decided_source,
                confidence=None if strict_crew else float(rec.get("confidence") or 0.0),
                elapsed_ms=int((time.perf_counter() - started) * 1000),
                llm_used=bool(rec.get("llm_used")),
                llm_reason=rec.get("llm_reason"),
                skip_reason=skip_reason,
            )

        if ((strict_crew and specialty_error) or t.assigned_worker_id or
                t.task_workers or t.completion_assignee_worker_id or t.status == "submitted"):
            skip_reason = (specialty_error if strict_crew else None) or "Task already has workers or is awaiting review; existing assignments were preserved"
            assignments.append({
                "task_id": t.task_id, "task_name": t.task_name,
                "assigned_worker_id": None, "assigned_worker_ids": [],
                "suggested_workers": [], "ai_used": bool(rec.get("llm_used")),
                "skipped": True, "skip_reason": skip_reason, **decision_meta, **diagnostics,
            })
            _log(skip_reason=skip_reason)
            continue

        # Vague-task guard: text could not identify a required trade and there
        # is no explicit trade -> never auto-assign (prevents e.g. "test/test"
        # being dumped on an arbitrary worker).
        if rec.get("low_confidence"):
            skip_reason = "Task text too vague to identify required trade; set explicit trade or specific description"
            assignments.append({
                "task_id": t.task_id,
                "task_name": t.task_name,
                "assigned_worker_id": None,
                "assigned_worker_ids": [],
                "suggested_workers": [],
                "ai_used": False if strict_crew else (bool(rec.get("llm_used")) or bool(_load_trade_matcher())),
                "skipped": True,
                "skip_reason": skip_reason,
                **decision_meta,
            })
            _log(skip_reason=skip_reason, source="skip")
            continue

        if strict_crew and len(suggested) < required_count:
            missing = required_count - len(suggested)
            if skill_count < required_count:
                detail = "not enough workers meet the required skill level"
            elif inferred_specialty:
                detail = f"not enough workers match the {inferred_specialty} specialty or support requirement"
            else:
                detail = "not enough eligible workers"
            skip_reason = f"Need {required_count}; found {len(suggested)}; short by {missing}: {detail}."
            assignments.append({"task_id": t.task_id, "task_name": t.task_name,
                "assigned_worker_id": None, "assigned_worker_ids": [],
                "suggested_workers": suggested, "ai_used": False, "skipped": True,
                "skip_reason": skip_reason, **decision_meta, **diagnostics})
            _log(skip_reason=skip_reason)
            continue

        # Missing-trade guard: the task demands a trade but no worker in the
        # current pool belongs to it -> skip rather than assign a wrong-trade
        # worker (would repeat the old "electric task assigned to carpenter" bug).
        if matched_trades:
            pool_trade_hit = any(
                (_worker_trade_group(w.trade) in matched_trades) or
                (strict_crew and level_rank(w.trade) >= level_rank(requested_level) > 0)
                for w in candidates
            )
            if not pool_trade_hit:
                skip_reason = "No worker with required trade ({}) is available in the worker pool; add a worker with that trade or edit the task".format(
                    "/".join(sorted(matched_trades))
                )
                assignments.append({
                    "task_id": t.task_id,
                    "task_name": t.task_name,
                    "assigned_worker_id": None,
                    "assigned_worker_ids": [],
                    "suggested_workers": [],
                    "ai_used": False if strict_crew else (bool(rec.get("llm_used")) or bool(_load_trade_matcher())),
                    "skipped": True,
                    "skip_reason": skip_reason,
                    **decision_meta,
                })
                _log(skip_reason=skip_reason)
                continue

        required_specialty = inferred_specialty if strict_crew else normalise_specialty(t.required_specialty)
        if required_specialty and not any(
            (assignment_worker_matches(worker, requested_level, required_specialty) if strict_crew else
             required_specialty in normalise_specialties(worker.specialties))
            for worker in candidates
        ):
            skip_reason = "No worker with required specialty ({}) is available in the attendance roster".format(required_specialty)
            assignments.append({
                "task_id": t.task_id, "task_name": t.task_name,
                "assigned_worker_id": None, "assigned_worker_ids": [],
                "suggested_workers": [],
                "ai_used": False if strict_crew else (bool(rec.get("llm_used")) or bool(_load_trade_matcher())),
                "skipped": True, "skip_reason": skip_reason, **decision_meta,
            })
            _log(skip_reason=skip_reason)
            continue

        # Pick up to top_k capable workers, ordered by match score (multi-worker).
        # The recommendation list intentionally includes alternatives so a
        # manager can review the whole pool.  It must not, however, turn a
        # lower-skilled alternative into an automatic assignment merely because
        # ``top_k`` is greater than the number of suitable workers.
        required_ranks = [level_rank(trade) for trade in matched_trades]
        required_ranks = [rank for rank in required_ranks if rank > 0]
        chosen_ids: List[int] = []
        for item in suggested:
            wid = item.get("worker_id") if isinstance(item, dict) else None
            if wid is None or int(wid) not in candidate_ids or int(wid) in chosen_ids:
                continue
            worker = next((candidate for candidate in candidates if candidate.worker_id == int(wid)), None)
            if strict_crew and not assignment_worker_matches(worker, requested_level, required_specialty):
                continue
            if not strict_crew and required_specialty and (
                worker is None or required_specialty not in normalise_specialties(worker.specialties)
            ):
                continue
            worker_rank = level_rank(_worker_trade_group(worker.trade) if worker else None)
            if required_ranks and not any(worker_rank >= required for required in required_ranks):
                continue
            chosen_ids.append(int(wid))
            if len(chosen_ids) >= max(1, required_count):
                break

        if strict_crew and len(chosen_ids) < required_count:
            skip_reason = "Not enough workers match the required skill level and specialty"
            assignments.append({
                "task_id": t.task_id, "task_name": t.task_name,
                "assigned_worker_id": None, "assigned_worker_ids": [],
                "suggested_workers": suggested, "ai_used": bool(rec.get("llm_used")),
                "skipped": True, "skip_reason": skip_reason, **decision_meta,
            })
            _log(skip_reason=skip_reason)
            continue

        if strict_crew and not dry_run:
            locked_workers = (db.query(Worker).filter(Worker.worker_id.in_(chosen_ids))
                              .order_by(Worker.worker_id).with_for_update().populate_existing().all())
            if len(locked_workers) != required_count or any(
                (not manager_owns_worker(db, project.manager_id, w.worker_id) if project and project.manager_id else not worker_in_project(db, w, t.project_id)) or
                not assignment_worker_matches(w, requested_level, required_specialty)
                for w in locked_workers
            ):
                skip_reason = "Worker availability or qualifications changed; run auto-assign again"
                assignments.append({
                    "task_id": t.task_id, "task_name": t.task_name,
                    "assigned_worker_id": None, "assigned_worker_ids": [],
                    "suggested_workers": [], "ai_used": False,
                    "skipped": True, "skip_reason": skip_reason, **decision_meta,
                })
                _log(skip_reason=skip_reason)
                continue

        undo_links = None
        undo_log_id = None
        if not dry_run and chosen_ids:
            if strict_crew:
                for worker in locked_workers:
                    join_project(db, worker, t.project_id)
            # SQLAlchemy flushes INSERTs before DELETEs within the same flush,
            # so replacing the collection directly would re-insert a kept
            # worker id and violate the unique (task_id, worker_id) constraint.
            # Delete existing links first, expire the collection so the next
            # load sees an empty DB, then attach the new ones.
            for tw in list(t.task_workers):
                db.delete(tw)
            db.flush()
            db.expire(t, ["task_workers"])
            t.task_workers = [TaskWorker(worker_id=wid) for wid in chosen_ids]
            t.assigned_worker_id = chosen_ids[0]
            start_assigned_pending_task(db, t, chosen_ids, actor_id=actor_id, actor_name=actor_name)
            db.flush()
            if strict_crew and not (t.completion_assignee_worker_id is not None or
                                    t.completion_photo_path or t.completion_note):
                undo_links = sorted(link.link_id for link in t.task_workers)
                undo_log_id = (db.query(func.max(TaskProgressLog.log_id))
                               .filter(TaskProgressLog.task_id == t.task_id).scalar() or 0)
        elif dry_run:
            for wid in chosen_ids:
                preview_loads[wid] += 1
                preview_project_loads[(wid, t.project_id)] += 1

        assignments.append({
            "task_id": t.task_id,
            "task_name": t.task_name,
            "assigned_worker_id": chosen_ids[0] if chosen_ids else None,
            "assigned_worker_ids": chosen_ids,
            "suggested_workers": suggested,
            "ai_used": False if strict_crew else (bool(rec.get("llm_used")) or bool(_load_trade_matcher())),
            "skipped": False,
            "skip_reason": None,
            "undo_assignment_links": undo_links,
            "undo_worker_ids": chosen_ids if undo_links is not None else None,
            "undo_progress_log_id": undo_log_id,
            "undo_status": (t.status or "pending").lower() if undo_links is not None else None,
            "undo_progress": t.progress if undo_links is not None else None,
            **decision_meta, **diagnostics,
        })
        _log(chosen_ids=chosen_ids)

    if not dry_run:
        db.commit()

    return {
        "project_id": project_id,
        "dry_run": dry_run,
        "assignments": assignments
    }

# ──────────────────────────────────────────────────────────────
#  AI Site Progress Prediction
# ──────────────────────────────────────────────────────────────

def predict_site_progress(db, project_id: int) -> Dict[str, Any]:
    """
    AI-powered site progress prediction.
    Analyses historical task completion trends, attendance, overdue patterns
    and uses Gemini to predict:
      - Estimated completion date
      - Predicted progress at 7/14/30/60/90-day milestones
      - Trend: ahead / on_track / behind / critical
      - Confidence level
      - Risk factors & recommendations
    Falls back to rule-based calculation if Gemini is unavailable.
    """
    today = date.today()
    since_7 = datetime.combine(today - timedelta(days=7), datetime.min.time())
    since_14 = datetime.combine(today - timedelta(days=14), datetime.min.time())
    since_30 = datetime.combine(today - timedelta(days=30), datetime.min.time())

    project = db.query(Project).filter(Project.project_id == project_id).first()
    if not project:
        return {"error": "Project not found"}

    # ── Core metrics ──
    all_tasks = db.query(Task).filter(Task.project_id == project_id).all()
    total_tasks = len(all_tasks)
    completed = sum(1 for t in all_tasks if is_terminal_task_status(t.status))
    in_progress = sum(1 for t in all_tasks if t.status == "in_progress")
    pending = sum(1 for t in all_tasks if t.status == "pending")
    overdue = sum(
        1
        for t in all_tasks
        if t.due_date and t.due_date < today and not is_terminal_task_status(t.status)
    )
    unassigned = sum(
        1
        for t in all_tasks
        if not t.assigned_worker_id and not is_terminal_task_status(t.status)
    )
    current_progress = round(completed / total_tasks * 100, 1) if total_tasks > 0 else 0.0

    # ── Scheduled progress (linear plan timeline vs actual) ──
    # scheduled_progress = % the project *should* be at today on the planned
    # start_date -> end_date timeline. Fall back to earliest/latest task due_date
    # when the project has no explicit start/end date.
    plan_start = project.start_date
    plan_end = project.end_date
    task_due_dates = [t.due_date for t in all_tasks if t.due_date]
    if plan_start is None and task_due_dates:
        plan_start = min(task_due_dates)
    if plan_end is None and task_due_dates:
        plan_end = max(task_due_dates)

    scheduled_progress = None
    if plan_start and plan_end:
        total_plan_days = (plan_end - plan_start).days
        if total_plan_days > 0:
            elapsed_plan_days = (today - plan_start).days
            if elapsed_plan_days <= 0:
                scheduled_progress = 0.0
            elif elapsed_plan_days >= total_plan_days:
                scheduled_progress = 100.0
            else:
                scheduled_progress = round(elapsed_plan_days / total_plan_days * 100, 1)
    progress_gap = round(current_progress - scheduled_progress, 1) if scheduled_progress is not None else None

    # ── Velocity (tasks completed per week, last 4 weeks) ──
    velocity_data = []
    for weeks_ago in range(4, 0, -1):
        week_start = today - timedelta(weeks=weeks_ago * 7)
        week_end = week_start + timedelta(days=7)
        # Heuristic: tasks marked completed between week_start and week_end
        # Since we don't have completion timestamps, we approximate:
        #   if today - start_date of tasks suggests recent completion
        # For now we use a fallback: divide completed by project lifetime in weeks
        pass

    # Simplified weekly velocity: estimate based on project duration
    if project.start_date:
        project_age_days = max((today - project.start_date).days, 1)
        project_age_weeks = max(project_age_days / 7, 1)
        weekly_velocity = completed / project_age_weeks
    else:
        weekly_velocity = max(completed / 4, 0.5) if completed > 0 else 0.5

    remaining_tasks = total_tasks - completed
    estimated_weeks_remaining = (remaining_tasks / weekly_velocity) if weekly_velocity > 0 else 999

    # Dataset-augmented estimate: standard workdays per trade for remaining tasks,
    # divided by workforce size (5 workdays/week).
    semantic_remaining_days = 0.0
    remaining_trade_mix: Dict[str, int] = defaultdict(int)
    workers_sem = get_project_workers(db, project_id)
    total_workers_sem = len(workers_sem)
    for t in all_tasks:
        if is_terminal_task_status(t.status):
            continue
        tt = f"{t.task_name} {t.description or ''}".lower()
        scores = _semantic_trade_scores(tt)
        best = max(scores, key=scores.get) if scores else None
        # Report the remaining mix at level granularity -- the fine-grained key
        # would no longer match anything the UI knows how to display.
        trade = trade_level(best) if best else None
        semantic_remaining_days += level_duration(trade, 1.5) if trade else 1.5
        if trade:
            remaining_trade_mix[trade] += 1
    if total_workers_sem > 0:
        semantic_weeks = semantic_remaining_days / max(total_workers_sem, 1) / 5.0
    else:
        semantic_weeks = 999.0
    # Blend velocity estimate with semantic workload estimate (50/50) when both sane.
    if estimated_weeks_remaining < 900 and semantic_weeks < 900:
        estimated_weeks_remaining = 0.5 * estimated_weeks_remaining + 0.5 * semantic_weeks
    elif semantic_weeks < 900:
        estimated_weeks_remaining = semantic_weeks
    rule_based_completion_date = today + timedelta(weeks=estimated_weeks_remaining)

    # ── Attendance trend ──
    workers = get_project_workers(db, project_id)
    total_workers = len(workers)

    att_7 = db.query(AttendanceLog).filter(
        AttendanceLog.project_id == project_id,
        AttendanceLog.check_in_time >= since_7,
        AttendanceLog.status.in_(("checked_in", "checked_out"))
    ).count()
    att_14 = db.query(AttendanceLog).filter(
        AttendanceLog.project_id == project_id,
        AttendanceLog.check_in_time >= since_14,
        AttendanceLog.status.in_(("checked_in", "checked_out"))
    ).count()
    att_30 = db.query(AttendanceLog).filter(
        AttendanceLog.project_id == project_id,
        AttendanceLog.check_in_time >= since_30,
        AttendanceLog.status.in_(("checked_in", "checked_out"))
    ).count()

    avg_daily_att_7 = round(att_7 / 7, 1) if att_7 > 0 else 0
    avg_daily_att_14 = round(att_14 / 14, 1) if att_14 > 0 else 0
    avg_daily_att_30 = round(att_30 / 30, 1) if att_30 > 0 else 0

    # ── Trend detection ──
    overdue_ratio = overdue / total_tasks if total_tasks > 0 else 0
    attendance_declining = avg_daily_att_7 < avg_daily_att_30 * 0.85 if avg_daily_att_30 > 0 else False

    # ── Rule-based trend & predictions ──
    if overdue_ratio > 0.3 or (attendance_declining and current_progress < 30):
        rule_trend = "critical"
    elif overdue_ratio > 0.15:
        rule_trend = "behind"
    elif current_progress > 70 and overdue == 0:
        rule_trend = "ahead"
    else:
        rule_trend = "on_track"

    # Predict progress at future milestones (rule-based)
    daily_velocity_pct = (weekly_velocity / 7 / total_tasks * 100) if total_tasks > 0 else 1.0
    pred_7d = min(100, round(current_progress + daily_velocity_pct * 7, 1))
    pred_14d = min(100, round(current_progress + daily_velocity_pct * 14, 1))
    pred_30d = min(100, round(current_progress + daily_velocity_pct * 30, 1))
    pred_60d = min(100, round(current_progress + daily_velocity_pct * 60, 1))
    pred_90d = min(100, round(current_progress + daily_velocity_pct * 90, 1))

    rule_risk_factors = []
    if overdue > 0:
        rule_risk_factors.append(f"{overdue} overdue task(s) — risk of cascading delays")
    if unassigned > 0:
        rule_risk_factors.append(f"{unassigned} unassigned task(s) — idle resources")
    if attendance_declining:
        rule_risk_factors.append("Declining attendance trend — reduced workforce on site")

    if project.end_date and rule_based_completion_date > project.end_date:
        days_late = (rule_based_completion_date - project.end_date).days
        rule_risk_factors.append(f"Predicted {days_late} days past deadline based on current velocity")

    rule_recommendations = []
    if overdue > 0:
        rule_recommendations.append(f"Prioritise {overdue} overdue tasks immediately")
    if unassigned > 0:
        rule_recommendations.append(f"Use AI Auto-Assign to allocate {unassigned} unassigned tasks")
    if attendance_declining:
        rule_recommendations.append("Review attendance policy — workforce declining")
    if daily_velocity_pct < 1.0 and total_tasks > 0:
        rule_recommendations.append("Consider adding shifts or subcontractors to increase velocity")
    if project.end_date and rule_based_completion_date > project.end_date:
        rule_recommendations.append(f"Re-negotiate deadline or fast-track critical-path tasks")

    # ── AI-powered refinement ──
    model = get_gemini_model()
    ai_llm_used = False
    ai_trend = rule_trend
    ai_confidence = 70.0
    ai_insights = ""
    ai_predicted_date = rule_based_completion_date
    ai_risk_factors = list(rule_risk_factors)
    ai_recommendations = list(rule_recommendations)
    ai_milestones = [
        {"label": "7 days", "predicted_progress": pred_7d},
        {"label": "14 days", "predicted_progress": pred_14d},
        {"label": "30 days", "predicted_progress": pred_30d},
        {"label": "60 days", "predicted_progress": pred_60d},
        {"label": "90 days", "predicted_progress": pred_90d},
    ]

    if model:
        prompt_data = {
            "project_name": project.project_name,
            "current_progress_pct": current_progress,
            "scheduled_progress_pct": scheduled_progress,
            "progress_gap_pct": progress_gap,
            "total_tasks": total_tasks,
            "completed": completed,
            "in_progress": in_progress,
            "pending": pending,
            "overdue": overdue,
            "unassigned": unassigned,
            "weekly_velocity_tasks": round(weekly_velocity, 2),
            "remaining_tasks": remaining_tasks,
            "total_workers": total_workers,
            "avg_daily_attendance_7d": avg_daily_att_7,
            "avg_daily_attendance_14d": avg_daily_att_14,
            "avg_daily_attendance_30d": avg_daily_att_30,
            "planned_start_date": project.start_date.isoformat() if project.start_date else None,
            "planned_end_date": project.end_date.isoformat() if project.end_date else None,
            "rule_based_completion_date": rule_based_completion_date.isoformat(),
            "rule_trend": rule_trend,
        }
        prompt = f"""You are a construction project analyst. Based on the following project data, predict the site progress trajectory. Respond ONLY with valid JSON, no markdown fences.

Project Data:
{json.dumps(prompt_data, ensure_ascii=False)}

Output format (strict JSON):
{{
  "trend": "<ahead|on_track|behind|critical>",
  "confidence": <integer 50-100, how confident the AI is in this prediction>,
  "predicted_completion_date": "<YYYY-MM-DD>",
  "ai_insights": "<2-3 sentence analysis in English. MUST compare current_progress_pct vs scheduled_progress_pct: state whether the project is ahead/behind the planned timeline and by how much (progress_gap_pct), and whether it can finish by the planned end date at the current pace. If scheduled_progress_pct is null, analyse the trajectory without the plan comparison.>",
  "risk_factors": ["<risk 1>", "<risk 2>", "<risk 3>"],
  "recommendations": ["<action 1>", "<action 2>", "<action 3>"],
  "milestones": [
    {{"label": "7 days", "predicted_progress": <float 0-100>}},
    {{"label": "14 days", "predicted_progress": <float 0-100>}},
    {{"label": "30 days", "predicted_progress": <float 0-100>}},
    {{"label": "60 days", "predicted_progress": <float 0-100>}},
    {{"label": "90 days", "predicted_progress": <float 0-100>}}
  ]
}}"""
        try:
            text = _gemini_text(prompt, max_output_tokens=2048, temperature=0.2)
            parsed = _extract_json(text or "")
            if isinstance(parsed, dict):
                ai_llm_used = True
                ai_trend = str(parsed.get("trend", rule_trend)).lower()
                ai_confidence = float(parsed.get("confidence", 70))
                ai_insights = str(parsed.get("ai_insights", ""))
                predicted_date_str = parsed.get("predicted_completion_date")
                if predicted_date_str:
                    try:
                        ai_predicted_date = date.fromisoformat(str(predicted_date_str))
                    except Exception as exc:
                        # The model returned a non-ISO date; keep the rule-based
                        # date instead of failing the whole forecast.
                        logger.debug("Ignoring unparsable predicted date %r: %s", predicted_date_str, exc)
                if parsed.get("risk_factors"):
                    ai_risk_factors = [str(r) for r in parsed["risk_factors"]]
                if parsed.get("recommendations"):
                    ai_recommendations = [str(r) for r in parsed["recommendations"]]
                if parsed.get("milestones"):
                    ai_milestones = parsed["milestones"]
        except Exception:
            pass

    if not ai_insights:
        trend_labels = {
            "ahead": f"Project is ahead of schedule at {current_progress}% completion.",
            "on_track": f"Project is progressing steadily at {current_progress}% completion.",
            "behind": f"Project is behind schedule — {overdue} overdue tasks and {current_progress}% completion.",
            "critical": f"Project is at critical risk — {overdue} overdue tasks, only {current_progress}% complete.",
        }
        ai_insights = trend_labels.get(ai_trend, f"Project at {current_progress}% completion.")
        if project.end_date:
            ai_insights += f" Planned end date: {project.end_date.isoformat()}."

    # ── Persist a snapshot for the prediction-accuracy history ──
    db.add(PredictionHistory(
        project_id=project_id,
        predicted_progress=current_progress,
        scheduled_progress=scheduled_progress,
        actual_progress=current_progress,
        predicted_completion_date=ai_predicted_date,
        trend=ai_trend,
        confidence=round(ai_confidence, 1),
    ))
    db.commit()

    return {
        "project_id": project_id,
        "project_name": project.project_name,
        "generated_at": datetime.utcnow().isoformat(),
        "current_progress": current_progress,
        "scheduled_progress": scheduled_progress,
        "progress_gap": progress_gap,
        "estimated_days_remaining": max((ai_predicted_date - today).days, 0),
        "planned_start_date": project.start_date.isoformat() if project.start_date else None,
        "planned_end_date": project.end_date.isoformat() if project.end_date else None,
        "predicted_completion_date": ai_predicted_date.isoformat(),
        "trend": ai_trend,
        "confidence": round(ai_confidence, 1),
        "ai_insights": ai_insights,
        "ai_used": ai_llm_used,
        "velocity": {
            "weekly_tasks_completed": round(weekly_velocity, 2),
            "remaining_tasks": remaining_tasks,
            "estimated_weeks_remaining": round(estimated_weeks_remaining, 1),
            "semantic_remaining_workdays": round(semantic_remaining_days, 1),
            "remaining_trade_mix": dict(remaining_trade_mix),
        },
        "attendance_trend": {
            "avg_daily_7d": avg_daily_att_7,
            "avg_daily_14d": avg_daily_att_14,
            "avg_daily_30d": avg_daily_att_30,
            "declining": attendance_declining,
            "total_workers": total_workers,
        },
        "risk_factors": ai_risk_factors,
        "recommendations": ai_recommendations,
        "milestones": ai_milestones,
    }
