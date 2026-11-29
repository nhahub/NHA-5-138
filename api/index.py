"""Vercel ASGI entrypoint for dawem-ai (lightweight cloud mode)."""

import logging
import os
import sys
from pathlib import Path

_CANDIDATES = [
    Path(__file__).resolve().parents[1] / "dawem" / "dawem-ai",
    Path.cwd() / "dawem" / "dawem-ai",
]
for _candidate in _CANDIDATES:
    _path_str = str(_candidate)
    if _candidate.is_dir() and _path_str not in sys.path:
        sys.path.insert(0, _path_str)

os.environ.setdefault("VERCEL", "1")
os.environ.setdefault("ACTIVE_LLM_PROVIDER", "auto")
os.environ.setdefault("EMBEDDER_BACKEND", "gemini")
os.environ.setdefault("CHUNK_STORE_BACKEND", "sqlite")
os.environ.setdefault("LOCAL_DB_PATH", "/tmp/dawem_local.db")
os.environ.setdefault("CHUNKS_DB_PATH", "/tmp/dawem_chunks.db")
os.environ.setdefault("DAWEM_CORS_ORIGINS", "*")

_logger = logging.getLogger(__name__)

try:
    from dawem_ai.api.app import app  # noqa: E402
    from dawem_ai.api.services import build_services_from_env  # noqa: E402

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
except Exception as startup_exc:
    from fastapi import FastAPI
    from fastapi.responses import JSONResponse

    _err_msg = f"{type(startup_exc).__name__}: {startup_exc}"
    _logger.exception("Vercel startup failure: %s", _err_msg)
    app = FastAPI(title="Dawem AI (Diagnostic)")

    @app.api_route("/{full_path:path}", methods=["GET", "POST", "PUT", "DELETE", "OPTIONS"])
    async def _startup_error(full_path: str):
        return JSONResponse(
            status_code=500,
            content={"code": "startup_error", "detail": _err_msg},
        )
