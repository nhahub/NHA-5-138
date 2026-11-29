"""Vector storage: the ``ChunkStore`` interface and its ChromaDB implementation.

Tenant isolation is enforced here, at the lowest layer: there is deliberately no query
method without ``user_id``, and every chunk is rejected at construction unless it carries
non-empty ``user_id`` and ``file_id``. All users share one collection; the metadata
filter is the isolation boundary, so it must never be optional.

Scores are cosine similarity in [0, 1] (Chroma returns cosine *distance* = 1 - similarity
for the ``cosine`` space; vectors are normalized by the embedder).
"""

from __future__ import annotations

import json
import os
import sqlite3
import threading
from dataclasses import dataclass
from typing import Any, Protocol, Sequence

__all__ = [
    "ChunkRecord",
    "ScoredChunk",
    "ChunkStore",
    "ChromaChunkStore",
    "SQLiteChunkStore",
]

DEFAULT_COLLECTION = "dawem_chunks"


@dataclass(frozen=True, slots=True)
class ChunkRecord:
    """A chunk ready to be stored. ``user_id`` / ``file_id`` are mandatory."""

    chunk_id: str
    user_id: str
    file_id: str
    file_name: str
    text: str
    embedding: list[float]
    chunk_index: int
    page_number: int | None = None  # None for non-paginated notes
    embedding_model: str = ""  # lets a future re-embedding migration find stale chunks

    def __post_init__(self) -> None:
        for name in ("chunk_id", "user_id", "file_id", "text"):
            value = getattr(self, name)
            if not isinstance(value, str) or not value.strip():
                raise ValueError(f"ChunkRecord.{name} must be a non-empty string")

    def metadata(self) -> dict[str, str | int]:
        meta: dict[str, str | int] = {
            "user_id": self.user_id,
            "file_id": self.file_id,
            "file_name": self.file_name,
            "chunk_index": self.chunk_index,
            "embedding_model": self.embedding_model,
        }
        if self.page_number is not None:  # Chroma metadata cannot hold None
            meta["page_number"] = self.page_number
        return meta


@dataclass(frozen=True, slots=True)
class ScoredChunk:
    chunk_id: str
    user_id: str
    file_id: str
    file_name: str
    text: str
    score: float  # cosine similarity clamped to [0, 1]
    page_number: int | None = None


class ChunkStore(Protocol):
    def add(self, records: Sequence[ChunkRecord]) -> None: ...

    def delete_file(self, *, user_id: str, file_id: str) -> None: ...

    def owns(self, *, user_id: str, file_id: str) -> bool:
        """True iff at least one chunk exists with BOTH this user_id and file_id."""

    def is_claimed_by_other(self, *, user_id: str, file_id: str) -> bool:
        """True iff chunks for ``file_id`` exist that belong to a different user."""

    def query(
        self,
        embedding: Sequence[float],
        *,
        user_id: str,
        file_ids: Sequence[str],
        top_k: int,
    ) -> list[ScoredChunk]:
        """Nearest chunks among ``user_id``'s chunks of ``file_ids``, best first."""


def _where(*conditions: dict[str, Any]) -> dict[str, Any]:
    return conditions[0] if len(conditions) == 1 else {"$and": list(conditions)}


class ChromaChunkStore:
    """ChromaDB-backed store. Pass ``persist_dir`` for disk, or ``client`` (e.g. an
    ``EphemeralClient``) for tests."""

    def __init__(
        self,
        persist_dir: str | None = None,
        *,
        client: Any | None = None,
        collection_name: str = DEFAULT_COLLECTION,
    ) -> None:
        if client is None:
            try:
                import chromadb
            except ImportError as exc:  # pragma: no cover
                raise ImportError("chromadb is not installed. Run: pip install chromadb") from exc
            client = chromadb.PersistentClient(path=persist_dir or "./.chroma")
        self._collection = client.get_or_create_collection(
            name=collection_name,
            metadata={"hnsw:space": "cosine"},
            embedding_function=None,  # we always supply vectors; never let Chroma embed
        )

    # ---- writes ------------------------------------------------------------- #
    def add(self, records: Sequence[ChunkRecord]) -> None:
        if not records:
            return
        self._collection.upsert(
            ids=[r.chunk_id for r in records],
            embeddings=[r.embedding for r in records],
            documents=[r.text for r in records],
            metadatas=[r.metadata() for r in records],
        )

    def delete_file(self, *, user_id: str, file_id: str) -> None:
        self._collection.delete(
            where=_where({"user_id": user_id}, {"file_id": file_id}),
        )

    # ---- ownership ---------------------------------------------------------- #
    def owns(self, *, user_id: str, file_id: str) -> bool:
        found = self._collection.get(
            where=_where({"user_id": user_id}, {"file_id": file_id}), limit=1, include=[]
        )
        return bool(found["ids"])

    def is_claimed_by_other(self, *, user_id: str, file_id: str) -> bool:
        found = self._collection.get(
            where=_where({"file_id": file_id}, {"user_id": {"$ne": user_id}}),
            limit=1,
            include=[],
        )
        return bool(found["ids"])

    # ---- search ------------------------------------------------------------- #
    def query(
        self,
        embedding: Sequence[float],
        *,
        user_id: str,
        file_ids: Sequence[str],
        top_k: int,
    ) -> list[ScoredChunk]:
        if not user_id or not file_ids:
            raise ValueError("query requires a user_id and at least one file_id")
        result = self._collection.query(
            query_embeddings=[list(embedding)],
            n_results=top_k,
            where=_where({"user_id": user_id}, {"file_id": {"$in": list(file_ids)}}),
            include=["documents", "metadatas", "distances"],
        )
        hits: list[ScoredChunk] = []
        for chunk_id, text, meta, distance in zip(
            result["ids"][0],
            result["documents"][0],
            result["metadatas"][0],
            result["distances"][0],
        ):
            hits.append(
                ScoredChunk(
                    chunk_id=chunk_id,
                    user_id=meta["user_id"],
                    file_id=meta["file_id"],
                    file_name=meta.get("file_name", ""),
                    text=text,
                    score=max(0.0, min(1.0, 1.0 - float(distance))),
                    page_number=meta.get("page_number"),
                )
            )
        hits.sort(key=lambda h: h.score, reverse=True)
        return hits


class SQLiteChunkStore:
    """Zero-dependency SQLite vector store compatible with free 512MB cloud containers."""

    def __init__(self, db_path: str | None = None) -> None:
        self._db_path = db_path or "./.dawem_chunks.db"
        if self._db_path != ":memory:":
            parent = os.path.dirname(os.path.abspath(self._db_path))
            if parent:
                os.makedirs(parent, exist_ok=True)
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(self._db_path, check_same_thread=False)
        self._conn.execute(
            """
            CREATE TABLE IF NOT EXISTS chunks (
                chunk_id TEXT PRIMARY KEY,
                user_id TEXT NOT NULL,
                file_id TEXT NOT NULL,
                file_name TEXT NOT NULL,
                text TEXT NOT NULL,
                embedding TEXT NOT NULL,
                chunk_index INTEGER NOT NULL,
                page_number INTEGER,
                embedding_model TEXT NOT NULL DEFAULT ''
            )
            """
        )
        self._conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_chunks_user_file ON chunks(user_id, file_id)"
        )
        self._conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_chunks_file ON chunks(file_id)"
        )
        self._conn.commit()

    def add(self, records: Sequence[ChunkRecord]) -> None:
        if not records:
            return
        rows = [
            (
                r.chunk_id,
                r.user_id,
                r.file_id,
                r.file_name,
                r.text,
                json.dumps(r.embedding),
                r.chunk_index,
                r.page_number,
                r.embedding_model,
            )
            for r in records
        ]
        with self._lock:
            self._conn.executemany(
                """
                INSERT INTO chunks (
                    chunk_id, user_id, file_id, file_name, text,
                    embedding, chunk_index, page_number, embedding_model
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(chunk_id) DO UPDATE SET
                    user_id=excluded.user_id,
                    file_id=excluded.file_id,
                    file_name=excluded.file_name,
                    text=excluded.text,
                    embedding=excluded.embedding,
                    chunk_index=excluded.chunk_index,
                    page_number=excluded.page_number,
                    embedding_model=excluded.embedding_model
                """,
                rows,
            )
            self._conn.commit()

    def delete_file(self, *, user_id: str, file_id: str) -> None:
        with self._lock:
            self._conn.execute(
                "DELETE FROM chunks WHERE user_id = ? AND file_id = ?",
                (user_id, file_id),
            )
            self._conn.commit()

    def owns(self, *, user_id: str, file_id: str) -> bool:
        with self._lock:
            row = self._conn.execute(
                "SELECT 1 FROM chunks WHERE user_id = ? AND file_id = ? LIMIT 1",
                (user_id, file_id),
            ).fetchone()
        return row is not None

    def is_claimed_by_other(self, *, user_id: str, file_id: str) -> bool:
        with self._lock:
            row = self._conn.execute(
                "SELECT 1 FROM chunks WHERE file_id = ? AND user_id != ? LIMIT 1",
                (file_id, user_id),
            ).fetchone()
        return row is not None

    def query(
        self,
        embedding: Sequence[float],
        *,
        user_id: str,
        file_ids: Sequence[str],
        top_k: int,
    ) -> list[ScoredChunk]:
        if not user_id or not file_ids:
            raise ValueError("query requires a user_id and at least one file_id")
        placeholders = ",".join("?" for _ in file_ids)
        sql = (
            f"SELECT chunk_id, user_id, file_id, file_name, text, embedding, page_number "
            f"FROM chunks WHERE user_id = ? AND file_id IN ({placeholders})"
        )
        with self._lock:
            rows = self._conn.execute(sql, [user_id, *file_ids]).fetchall()

        q = list(embedding)
        hits: list[ScoredChunk] = []
        for chunk_id, uid, fid, fname, text, emb_json, page_num in rows:
            vec = json.loads(emb_json)
            dot = sum(a * b for a, b in zip(q, vec)) if len(q) == len(vec) else 0.0
            score = max(0.0, min(1.0, float(dot)))
            hits.append(
                ScoredChunk(
                    chunk_id=chunk_id,
                    user_id=uid,
                    file_id=fid,
                    file_name=fname,
                    text=text,
                    score=score,
                    page_number=page_num,
                )
            )
        hits.sort(key=lambda h: h.score, reverse=True)
        return hits[:top_k]
