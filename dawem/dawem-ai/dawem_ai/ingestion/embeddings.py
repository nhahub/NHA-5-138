"""Local embeddings (no API calls, no cost).

``Embedder`` is the only interface the rest of the package uses, so tests inject a fake
and a different backend (e.g. Bedrock Titan) is one new class. Vectors are L2-normalized
so cosine similarity == dot product and the Chroma cosine space yields scores in [0, 1].
"""

from __future__ import annotations

import hashlib
import math
import os
import re
from typing import Protocol, Sequence, runtime_checkable

__all__ = [
    "Embedder",
    "SentenceTransformerEmbedder",
    "GeminiEmbedder",
    "DEFAULT_EMBEDDING_MODEL",
]

DEFAULT_EMBEDDING_MODEL = "sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2"
DEFAULT_GEMINI_EMBEDDING_MODEL = "gemini-embedding-001"
_TOKEN_RE = re.compile(r"\w+", re.UNICODE)


@runtime_checkable
class Embedder(Protocol):
    model_name: str

    def embed_documents(self, texts: Sequence[str]) -> list[list[float]]: ...

    def embed_query(self, text: str) -> list[float]: ...


class SentenceTransformerEmbedder:
    """``sentence-transformers`` model, loaded lazily on first use."""

    def __init__(self, model_name: str = DEFAULT_EMBEDDING_MODEL, batch_size: int = 32) -> None:
        self.model_name = model_name
        self.batch_size = batch_size
        self._model = None

    @classmethod
    def from_env(cls) -> SentenceTransformerEmbedder:
        model_name = os.environ.get("EMBEDDING_MODEL", "").strip() or DEFAULT_EMBEDDING_MODEL
        return cls(model_name)

    def _load(self):
        if self._model is None:
            try:
                from sentence_transformers import SentenceTransformer
            except ImportError as exc:  # pragma: no cover
                raise ImportError(
                    "sentence-transformers is not installed. "
                    "Run: pip install sentence-transformers"
                ) from exc
            self._model = SentenceTransformer(self.model_name)
        return self._model

    def embed_documents(self, texts: Sequence[str]) -> list[list[float]]:
        if not texts:
            return []
        vectors = self._load().encode(
            list(texts),
            batch_size=self.batch_size,
            normalize_embeddings=True,
            show_progress_bar=False,
        )
        return vectors.tolist()

    def embed_query(self, text: str) -> list[float]:
        return self.embed_documents([text])[0]


def _l2_normalize(vec: list[float]) -> list[float]:
    norm = math.sqrt(sum(v * v for v in vec))
    if norm <= 0.0:
        return vec
    return [v / norm for v in vec]


def _hashed_embedding(text: str, dim: int = 256) -> list[float]:
    """Lightweight deterministic multilingual vector fallback when local/API embedders are unavailable."""
    vec = [0.0] * dim
    tokens = _TOKEN_RE.findall(text.lower())
    if not tokens:
        return vec
    for tok in tokens:
        idx = int.from_bytes(hashlib.blake2b(tok.encode("utf-8"), digest_size=4).digest(), "little") % dim
        vec[idx] += 1.0
        for i in range(max(0, len(tok) - 2)):
            gram = tok[i : i + 3]
            g_idx = int.from_bytes(hashlib.blake2b(gram.encode("utf-8"), digest_size=4).digest(), "little") % dim
            vec[g_idx] += 0.5
    return _l2_normalize(vec)


class GeminiEmbedder:
    """Zero-torch API embedder via ``google-genai`` with deterministic offline fallback."""

    def __init__(
        self,
        api_keys: Sequence[str] = (),
        model_name: str = DEFAULT_GEMINI_EMBEDDING_MODEL,
        batch_size: int = 32,
        output_dimensionality: int = 256,
    ) -> None:
        self.api_keys = [k.strip() for k in api_keys if k and k.strip()]
        self.model_name = model_name
        self.batch_size = batch_size
        self.output_dimensionality = output_dimensionality

    @classmethod
    def from_env(cls) -> GeminiEmbedder:
        keys: list[str] = []
        seen: set[str] = set()
        for var in ("GEMINI_API_KEY", "GEMINI_API_KEYS"):
            for part in os.environ.get(var, "").split(","):
                k = part.strip()
                if k and k not in seen:
                    seen.add(k)
                    keys.append(k)
        model_name = os.environ.get("GEMINI_EMBEDDING_MODEL", "").strip() or DEFAULT_GEMINI_EMBEDDING_MODEL
        return cls(api_keys=keys, model_name=model_name)

    def embed_documents(self, texts: Sequence[str]) -> list[list[float]]:
        if not texts:
            return []
        items = list(texts)
        if self.api_keys:
            try:
                from google import genai
                from google.genai import types

                for key in self.api_keys:
                    try:
                        client = genai.Client(api_key=key)
                        out: list[list[float]] = []
                        for start in range(0, len(items), self.batch_size):
                            batch = items[start : start + self.batch_size]
                            resp = client.models.embed_content(
                                model=self.model_name,
                                contents=batch,
                                config=types.EmbedContentConfig(
                                    output_dimensionality=self.output_dimensionality
                                ),
                            )
                            for emb in resp.embeddings or ():
                                out.append(_l2_normalize(list(emb.values)))
                        if len(out) == len(items):
                            return out
                    except Exception:
                        continue
            except ImportError:
                pass
        return [_hashed_embedding(t, dim=self.output_dimensionality) for t in items]

    def embed_query(self, text: str) -> list[float]:
        return self.embed_documents([text])[0]
