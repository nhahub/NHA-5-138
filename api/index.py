"""Vercel ASGI entrypoint for dawem-ai (lightweight cloud mode)."""

import logging
import os
import sys
from pathlib import Path

_AI_ROOT = str(Path(__file__).resolve().parents[1] / "dawem" / "dawem-ai")
if _AI_ROOT not in sys.path:
    sys.path.insert(0, _AI_ROOT)

os.environ.setdefault("VERCEL", "1")
os.environ.setdefault("ACTIVE_LLM_PROVIDER", "auto")
os.environ.setdefault("EMBEDDER_BACKEND", "gemini")
os.environ.setdefault("CHUNK_STORE_BACKEND", "sqlite")
os.environ.setdefault("LOCAL_DB_PATH", "/tmp/dawem_local.db")
os.environ.setdefault("CHUNKS_DB_PATH", "/tmp/dawem_chunks.db")
os.environ.setdefault("DAWEM_CORS_ORIGINS", "*")

from dawem_ai.api.app import app  # noqa: E402
from dawem_ai.api.services import build_services_from_env  # noqa: E402

_logger = logging.getLogger(__name__)

if app.state.services is None and any(
    os.environ.get(k, "").strip()
    for k in (
        "GEMINI_API_KEY",
        "GEMINI_API_KEYS",
        "GROQ_API_KEY",
        "GROQ_API_KEYS",
        "OPENROUTER_API_KEY",
        "OPENROUTER_API_KEYS",
    )
):
    try:
        app.state.services = build_services_from_env()
    except Exception as exc:
        _logger.warning("Deferred services initialization on import: %s", type(exc).__name__)
