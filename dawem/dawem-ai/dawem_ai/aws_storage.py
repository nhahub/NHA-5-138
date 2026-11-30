"""Permanent AWS DynamoDB + S3 persistence for dawem-ai serverless deployments.

Replaces ephemeral `/tmp/*.db` SQLite files in AWS Lambda so user accounts,
avatars, goals/streaks/XP state (`/local/*`), and indexed RAG document chunks
persist durably across cold starts and redeployments at $0 idle cost.

Key layout in the shared single-table DynamoDB (`PK` / `SK`):
- `PK = LOCALEMAIL#<email>`, `SK = ACCOUNT`  -> email uniqueness lock + `user_id`
- `PK = LOCALUSER#<user_id>`, `SK = ACCOUNT` -> user profile + `password_hash`
- `PK = RAGFILE#<file_id>`,   `SK = OWNER`   -> document ownership (`user_id`)

Large JSON/blob payloads live in the private encrypted S3 bucket (`FILES_BUCKET`):
- `app-state/<user_id>/state.json`  -> user goals, tasks, quizzes, XP, streaks
- `app-state/<user_id>/avatar.txt`  -> base64 profile image (up to 2.5 MB)
- `rag-chunks/<user_id>/<file_id>.json` -> chunk texts + normalized embeddings
"""

from __future__ import annotations

import json
import os
import uuid
from datetime import datetime, timezone
from typing import Any, Sequence

from dawem_ai.api.local_db import (
    AccountNotFoundError,
    EmailExistsError,
    InvalidPasswordError,
    _hash_password,
    _verify_password,
)
from dawem_ai.ingestion import (
    Boto3S3Fetcher,
    IndexingService,
)
from dawem_ai.ingestion.store import ChunkRecord, ScoredChunk
from dawem_ai.pipelines import PlanPipeline, QuizPipeline
from dawem_ai.retrieval import Retriever


def _utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _is_s3_missing(exc: Exception) -> bool:
    resp = getattr(exc, "response", None) or {}
    code = (resp.get("Error") or {}).get("Code", "")
    return code in ("NoSuchKey", "404", "NotFound")


def _is_ddb_condition_failed(exc: Exception) -> bool:
    resp = getattr(exc, "response", None) or {}
    code = (resp.get("Error") or {}).get("Code", "")
    return code in ("TransactionCanceledException", "ConditionalCheckFailedException")


class AwsLocalStore:
    """DynamoDB + S3 implementation of `LocalStore` for `/local/*` endpoints."""

    def __init__(
        self,
        *,
        table_name: str,
        bucket_name: str,
        ddb_client: Any | None = None,
        s3_client: Any | None = None,
    ) -> None:
        if not table_name or not bucket_name:
            raise ValueError("AwsLocalStore requires non-empty table_name and bucket_name")
        self.table_name = table_name
        self.bucket_name = bucket_name
        if ddb_client is None or s3_client is None:
            import boto3

            ddb_client = ddb_client or boto3.client("dynamodb")
            s3_client = s3_client or boto3.client("s3")
        self._ddb = ddb_client
        self._s3 = s3_client

    @classmethod
    def from_env(cls) -> AwsLocalStore:
        return cls(
            table_name=os.environ.get("DYNAMODB_TABLE") or os.environ.get("TABLE_NAME", ""),
            bucket_name=os.environ.get("FILES_BUCKET", ""),
        )

    @staticmethod
    def _state_key(user_id: str) -> str:
        return f"app-state/{user_id}/state.json"

    @staticmethod
    def _avatar_key(user_id: str) -> str:
        return f"app-state/{user_id}/avatar.txt"

    def _put_s3_text(self, key: str, text: str, content_type: str = "application/json") -> None:
        self._s3.put_object(
            Bucket=self.bucket_name,
            Key=key,
            Body=text.encode("utf-8"),
            ContentType=content_type,
        )

    def _get_s3_text(self, key: str) -> str | None:
        try:
            res = self._s3.get_object(Bucket=self.bucket_name, Key=key)
            return res["Body"].read().decode("utf-8")
        except Exception as exc:
            if _is_s3_missing(exc):
                return None
            raise

    def _delete_s3(self, key: str) -> None:
        self._s3.delete_object(Bucket=self.bucket_name, Key=key)

    def _get_user_item(self, user_id: str) -> dict[str, Any] | None:
        res = self._ddb.get_item(
            TableName=self.table_name,
            Key={"PK": {"S": f"LOCALUSER#{user_id}"}, "SK": {"S": "ACCOUNT"}},
            ConsistentRead=True,
        )
        raw = res.get("Item")
        if not raw:
            return None
        return {
            "user_id": raw["user_id"]["S"],
            "name": raw["name"]["S"],
            "email": raw["email"]["S"],
            "password_hash": raw["password_hash"]["S"],
            "has_avatar": raw.get("has_avatar", {}).get("BOOL", False),
        }

    def register(
        self,
        *,
        name: str,
        email: str,
        password: str,
        avatar_base64: str | None = None,
    ) -> dict[str, Any]:
        normalized = email.strip().lower()
        clean_name = name.strip()
        if not normalized or not clean_name:
            raise ValueError("Name and email are required")

        user_id = f"u-{uuid.uuid4().hex[:16]}"
        now = _utc_now()
        pw_hash = _hash_password(password)
        clean_avatar = avatar_base64.strip() if avatar_base64 and avatar_base64.strip() else None

        try:
            self._ddb.transact_write_items(
                TransactItems=[
                    {
                        "Put": {
                            "TableName": self.table_name,
                            "Item": {
                                "PK": {"S": f"LOCALEMAIL#{normalized}"},
                                "SK": {"S": "ACCOUNT"},
                                "entity": {"S": "LocalEmail"},
                                "user_id": {"S": user_id},
                                "created_at": {"S": now},
                            },
                            "ConditionExpression": "attribute_not_exists(PK)",
                        }
                    },
                    {
                        "Put": {
                            "TableName": self.table_name,
                            "Item": {
                                "PK": {"S": f"LOCALUSER#{user_id}"},
                                "SK": {"S": "ACCOUNT"},
                                "entity": {"S": "LocalUser"},
                                "user_id": {"S": user_id},
                                "name": {"S": clean_name},
                                "email": {"S": normalized},
                                "password_hash": {"S": pw_hash},
                                "has_avatar": {"BOOL": bool(clean_avatar)},
                                "created_at": {"S": now},
                            },
                            "ConditionExpression": "attribute_not_exists(PK)",
                        }
                    },
                ]
            )
        except Exception as exc:
            if _is_ddb_condition_failed(exc):
                raise EmailExistsError() from exc
            raise

        self._put_s3_text(self._state_key(user_id), "{}")
        if clean_avatar:
            self._put_s3_text(self._avatar_key(user_id), clean_avatar, content_type="text/plain")

        return {
            "user_id": user_id,
            "name": clean_name,
            "email": normalized,
            "avatar_base64": clean_avatar,
            "state": {},
        }

    def login(self, *, email: str, password: str) -> dict[str, Any]:
        normalized = email.strip().lower()
        email_res = self._ddb.get_item(
            TableName=self.table_name,
            Key={"PK": {"S": f"LOCALEMAIL#{normalized}"}, "SK": {"S": "ACCOUNT"}},
            ConsistentRead=True,
        )
        email_item = email_res.get("Item")
        if not email_item:
            raise AccountNotFoundError()

        user = self._get_user_item(email_item["user_id"]["S"])
        if user is None:
            raise AccountNotFoundError()
        if not _verify_password(password, user["password_hash"]):
            raise InvalidPasswordError()

        state_raw = self._get_s3_text(self._state_key(user["user_id"]))
        state = json.loads(state_raw) if state_raw else {}
        avatar = self._get_s3_text(self._avatar_key(user["user_id"])) if user["has_avatar"] else None

        return {
            "user_id": user["user_id"],
            "name": user["name"],
            "email": user["email"],
            "avatar_base64": avatar,
            "state": state,
        }

    def get_state(self, user_id: str) -> dict[str, Any]:
        user = self._get_user_item(user_id)
        if user is None:
            raise AccountNotFoundError()
        state_raw = self._get_s3_text(self._state_key(user_id))
        state = json.loads(state_raw) if state_raw else {}
        avatar = self._get_s3_text(self._avatar_key(user_id)) if user["has_avatar"] else None
        return {"state": state, "avatar_base64": avatar}

    def update_avatar(self, user_id: str, avatar_base64: str | None) -> None:
        clean_avatar = avatar_base64.strip() if avatar_base64 and avatar_base64.strip() else None
        try:
            self._ddb.update_item(
                TableName=self.table_name,
                Key={"PK": {"S": f"LOCALUSER#{user_id}"}, "SK": {"S": "ACCOUNT"}},
                UpdateExpression="SET has_avatar = :h, updated_at = :u",
                ConditionExpression="attribute_exists(PK)",
                ExpressionAttributeValues={
                    ":h": {"BOOL": bool(clean_avatar)},
                    ":u": {"S": _utc_now()},
                },
            )
        except Exception as exc:
            if _is_ddb_condition_failed(exc):
                raise AccountNotFoundError() from exc
            raise

        if clean_avatar:
            self._put_s3_text(self._avatar_key(user_id), clean_avatar, content_type="text/plain")
        else:
            self._delete_s3(self._avatar_key(user_id))

    def save_state(self, user_id: str, state: dict[str, Any]) -> None:
        if self._get_user_item(user_id) is None:
            raise AccountNotFoundError()
        self._put_s3_text(self._state_key(user_id), json.dumps(state))


class AwsChunkStore:
    """DynamoDB + S3 implementation of `ChunkStore` for durable RAG chunks."""

    def __init__(
        self,
        *,
        table_name: str,
        bucket_name: str,
        ddb_client: Any | None = None,
        s3_client: Any | None = None,
    ) -> None:
        if not table_name or not bucket_name:
            raise ValueError("AwsChunkStore requires non-empty table_name and bucket_name")
        self.table_name = table_name
        self.bucket_name = bucket_name
        if ddb_client is None or s3_client is None:
            import boto3

            ddb_client = ddb_client or boto3.client("dynamodb")
            s3_client = s3_client or boto3.client("s3")
        self._ddb = ddb_client
        self._s3 = s3_client

    @classmethod
    def from_env(cls) -> AwsChunkStore:
        return cls(
            table_name=os.environ.get("DYNAMODB_TABLE") or os.environ.get("TABLE_NAME", ""),
            bucket_name=os.environ.get("FILES_BUCKET", ""),
        )

    @staticmethod
    def _chunks_key(user_id: str, file_id: str) -> str:
        return f"rag-chunks/{user_id}/{file_id}.json"

    def _get_owner(self, file_id: str) -> str | None:
        res = self._ddb.get_item(
            TableName=self.table_name,
            Key={"PK": {"S": f"RAGFILE#{file_id}"}, "SK": {"S": "OWNER"}},
            ConsistentRead=True,
        )
        item = res.get("Item")
        return item["user_id"]["S"] if item else None

    def _read_file_chunks(self, user_id: str, file_id: str) -> list[dict[str, Any]]:
        try:
            res = self._s3.get_object(
                Bucket=self.bucket_name, Key=self._chunks_key(user_id, file_id)
            )
            return json.loads(res["Body"].read().decode("utf-8"))
        except Exception as exc:
            if _is_s3_missing(exc):
                return []
            raise

    def add(self, records: Sequence[ChunkRecord]) -> None:
        if not records:
            return
        grouped: dict[tuple[str, str], list[ChunkRecord]] = {}
        for r in records:
            grouped.setdefault((r.user_id, r.file_id), []).append(r)

        now = _utc_now()
        for (uid, fid), batch in grouped.items():
            existing = {c["chunk_id"]: c for c in self._read_file_chunks(uid, fid)}
            for r in batch:
                existing[r.chunk_id] = {
                    "chunk_id": r.chunk_id,
                    "user_id": r.user_id,
                    "file_id": r.file_id,
                    "file_name": r.file_name,
                    "text": r.text,
                    "embedding": list(r.embedding),
                    "chunk_index": r.chunk_index,
                    "page_number": r.page_number,
                    "embedding_model": r.embedding_model,
                }
            ordered = sorted(existing.values(), key=lambda c: c["chunk_index"])
            self._s3.put_object(
                Bucket=self.bucket_name,
                Key=self._chunks_key(uid, fid),
                Body=json.dumps(ordered).encode("utf-8"),
                ContentType="application/json",
            )
            self._ddb.put_item(
                TableName=self.table_name,
                Item={
                    "PK": {"S": f"RAGFILE#{fid}"},
                    "SK": {"S": "OWNER"},
                    "entity": {"S": "RagFile"},
                    "user_id": {"S": uid},
                    "file_id": {"S": fid},
                    "updated_at": {"S": now},
                },
            )

    def delete_file(self, *, user_id: str, file_id: str) -> None:
        owner = self._get_owner(file_id)
        if owner != user_id:
            return
        self._s3.delete_object(Bucket=self.bucket_name, Key=self._chunks_key(user_id, file_id))
        self._ddb.delete_item(
            TableName=self.table_name,
            Key={"PK": {"S": f"RAGFILE#{file_id}"}, "SK": {"S": "OWNER"}},
        )

    def owns(self, *, user_id: str, file_id: str) -> bool:
        return self._get_owner(file_id) == user_id

    def is_claimed_by_other(self, *, user_id: str, file_id: str) -> bool:
        owner = self._get_owner(file_id)
        return owner is not None and owner != user_id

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

        q = list(embedding)
        hits: list[ScoredChunk] = []
        seen_fids: set[str] = set()
        for fid in file_ids:
            if fid in seen_fids:
                continue
            seen_fids.add(fid)
            for row in self._read_file_chunks(user_id, fid):
                if row.get("user_id") != user_id:
                    continue
                vec = row["embedding"]
                dot = sum(a * b for a, b in zip(q, vec)) if len(q) == len(vec) else 0.0
                score = max(0.0, min(1.0, float(dot)))
                hits.append(
                    ScoredChunk(
                        chunk_id=row["chunk_id"],
                        user_id=row["user_id"],
                        file_id=row["file_id"],
                        file_name=row.get("file_name", ""),
                        text=row["text"],
                        score=score,
                        page_number=row.get("page_number"),
                    )
                )
        hits.sort(key=lambda h: h.score, reverse=True)
        return hits[:top_k]


def build_aws_services_from_env():
    """Build `Services` backed by durable `AwsChunkStore` (DynamoDB + S3)."""
    from dawem_ai.api.services import Services, _build_embedder_from_env, build_provider_from_env

    store = AwsChunkStore.from_env()
    embedder = _build_embedder_from_env()
    provider = build_provider_from_env()
    threshold = float(os.environ.get("RELEVANCE_THRESHOLD", "0.35"))

    plan_retriever = Retriever(
        store,
        embedder,
        top_k=int(os.environ.get("PLAN_TOP_K", "16")),
        relevance_threshold=threshold,
    )
    quiz_retriever = Retriever(
        store,
        embedder,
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
        s3=Boto3S3Fetcher(),
    )
