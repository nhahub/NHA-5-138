"""Wiring: build the real object graph from environment variables.

Tests (and the team's integration tests) construct ``Services`` directly with fakes.
"""

from __future__ import annotations

import logging
import os
from dataclasses import dataclass

from dawem_ai.ingestion import (
    Boto3S3Fetcher,
    ChromaChunkStore,
    GeminiEmbedder,
    IndexingService,
    S3Fetcher,
    SQLiteChunkStore,
    SentenceTransformerEmbedder,
)
from dawem_ai.llm.provider import (
    DEFAULT_GEMINI_MODEL,
    DEFAULT_GROQ_MODEL,
    DEFAULT_OPENROUTER_MODEL,
    AiProvider,
    FallbackProvider,
    GeminiProvider,
    GroqProvider,
    OpenRouterProvider,
)
from dawem_ai.pipelines import PlanPipeline, QuizPipeline
from dawem_ai.retrieval import Retriever

__all__ = ["Services", "build_provider_from_env", "build_services_from_env"]

logger = logging.getLogger(__name__)


@dataclass(frozen=True, slots=True)
class Services:
    indexer: IndexingService
    plans: PlanPipeline
    quizzes: QuizPipeline
    s3: S3Fetcher | None = None  # only needed by POST /files/index-s3


def _read_api_keys(*var_names: str) -> list[str]:
    """Read one or more comma-separated API keys across env vars, preserving order."""
    keys: list[str] = []
    seen: set[str] = set()
    for name in var_names:
        raw = os.environ.get(name, "")
        for part in raw.split(","):
            key = part.strip()
            if key and key not in seen:
                seen.add(key)
                keys.append(key)
    return keys


def _build_gemini_providers() -> list[AiProvider]:
    keys = _read_api_keys("GEMINI_API_KEY", "GEMINI_API_KEYS")
    if not keys:
        return []
    model = os.environ.get("GEMINI_MODEL", "").strip() or DEFAULT_GEMINI_MODEL
    kwargs = _llm_kwargs_from_env()
    return [GeminiProvider(api_key=key, model=model, **kwargs) for key in keys]


def _build_groq_providers() -> list[AiProvider]:
    keys = _read_api_keys("GROQ_API_KEY", "GROQ_API_KEYS")
    if not keys:
        return []
    model = os.environ.get("GROQ_MODEL", "").strip() or DEFAULT_GROQ_MODEL
    kwargs = _llm_kwargs_from_env()
    return [GroqProvider(api_key=key, model=model, **kwargs) for key in keys]


def _build_openrouter_providers() -> list[AiProvider]:
    keys = _read_api_keys("OPENROUTER_API_KEY", "OPENROUTER_API_KEYS")
    if not keys:
        return []
    model = os.environ.get("OPENROUTER_MODEL", "").strip() or DEFAULT_OPENROUTER_MODEL
    kwargs = _llm_kwargs_from_env()
    return [OpenRouterProvider(api_key=key, model=model, **kwargs) for key in keys]


def _llm_kwargs_from_env() -> dict[str, int | float]:
    return {
        "max_retries": int(os.environ.get("LLM_MAX_RETRIES", "3")),
        "max_repair_attempts": int(os.environ.get("LLM_MAX_REPAIR_ATTEMPTS", "2")),
        "request_timeout_s": float(os.environ.get("LLM_REQUEST_TIMEOUT_S", "60")),
    }


def build_provider_from_env() -> AiProvider:
    """Select provider via ``ACTIVE_LLM_PROVIDER`` (``gemini`` | ``groq`` | ``openrouter`` | ``auto``).

    Supports multiple comma-separated keys in ``GEMINI_API_KEY`` / ``GEMINI_API_KEYS``,
    ``GROQ_API_KEY`` / ``GROQ_API_KEYS``, and ``OPENROUTER_API_KEY`` / ``OPENROUTER_API_KEYS``.
    ``auto`` (default) tries Gemini keys, then Groq keys, then OpenRouter keys in order.
    """
    active = os.environ.get("ACTIVE_LLM_PROVIDER", "auto").strip().lower()
    if active == "gemini":
        providers = _build_gemini_providers()
        if not providers:
            raise ValueError("GEMINI_API_KEY is not set")
        return providers[0] if len(providers) == 1 else FallbackProvider(providers)
    if active == "groq":
        providers = _build_groq_providers()
        if not providers:
            raise ValueError("GROQ_API_KEY is not set")
        return providers[0] if len(providers) == 1 else FallbackProvider(providers)
    if active == "openrouter":
        providers = _build_openrouter_providers()
        if not providers:
            raise ValueError("OPENROUTER_API_KEY is not set")
        return providers[0] if len(providers) == 1 else FallbackProvider(providers)
    if active not in ("", "auto"):
        raise ValueError(
            f"Unknown ACTIVE_LLM_PROVIDER={active!r}; expected 'gemini', 'groq', 'openrouter', or 'auto'"
        )

    providers = [
        *_build_gemini_providers(),
        *_build_groq_providers(),
        *_build_openrouter_providers(),
    ]
    if not providers:
        raise ValueError(
            "Set GEMINI_API_KEY, GROQ_API_KEY, and/or OPENROUTER_API_KEY to start the service"
        )
    return providers[0] if len(providers) == 1 else FallbackProvider(providers)


def _build_chunk_store_from_env():
    backend = os.environ.get("CHUNK_STORE_BACKEND", "").strip().lower()
    default_db = "/tmp/dawem_local.db" if os.environ.get("VERCEL") else "./.dawem_local.db"
    sqlite_path = os.environ.get("CHUNKS_DB_PATH") or os.environ.get("LOCAL_DB_PATH", default_db)
    if backend == "sqlite":
        return SQLiteChunkStore(sqlite_path)
    if backend != "chroma":
        try:
            import chromadb  # noqa: F401
        except ImportError:
            return SQLiteChunkStore(sqlite_path)
    return ChromaChunkStore(os.environ.get("CHROMA_PERSIST_DIR", "./.chroma"))


def _build_embedder_from_env():
    backend = os.environ.get("EMBEDDER_BACKEND", "").strip().lower()
    if backend == "gemini":
        return GeminiEmbedder.from_env()
    if backend != "local":
        try:
            import sentence_transformers  # noqa: F401
        except ImportError:
            return GeminiEmbedder.from_env()
    return SentenceTransformerEmbedder.from_env()


def build_services_from_env() -> Services:
    store = _build_chunk_store_from_env()
    embedder = _build_embedder_from_env()
    provider = build_provider_from_env()
    threshold = float(os.environ.get("RELEVANCE_THRESHOLD", "0.35"))

    # Plans and quizzes want more context than a single-question lookup.
    plan_retriever = Retriever(
        store, embedder,
        top_k=int(os.environ.get("PLAN_TOP_K", "16")),
        relevance_threshold=threshold,
    )
    quiz_retriever = Retriever(
        store, embedder,
        top_k=int(os.environ.get("QUIZ_TOP_K", "12")),
        relevance_threshold=threshold,
    )
    return Services(
        indexer=IndexingService.from_env(store, embedder),
        plans=PlanPipeline(
            plan_retriever,
            provider,
            batch_days=int(os.environ.get("PLAN_BATCH_DAYS", "7")),
            topic_and_quiz_per_day=True,
        ),
        quizzes=QuizPipeline(
            quiz_retriever,
            provider,
            broad_chunks=int(os.environ.get("QUIZ_BROAD_CHUNKS", "12")),
        ),
        s3=Boto3S3Fetcher(),  # boto3 is imported on first use, not at startup
    )
