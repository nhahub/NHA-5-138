"""Vercel ASGI entrypoint for dawem-ai (lightweight cloud mode)."""

import os
import sys
from pathlib import Path

_CANDIDATES = [
    Path(__file__).resolve().parents[1] / "dawem" / "dawem-ai",
    Path.cwd() / "dawem" / "dawem-ai",
    Path("/var/task/dawem/dawem-ai"),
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

from dawem_ai.api.app import app  # noqa: E402, F401
