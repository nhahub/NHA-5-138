"""Offline unit & FastAPI integration tests for permanent AWS DynamoDB + S3 storage."""

from __future__ import annotations

import io
from typing import Any

import pytest
from fastapi.testclient import TestClient

from dawem_ai.api.app import create_app
from dawem_ai.api.local_db import (
    AccountNotFoundError,
    EmailExistsError,
    InvalidPasswordError,
)
from dawem_ai.aws_storage import AwsChunkStore, AwsLocalStore
from dawem_ai.ingestion.store import ChunkRecord


class FakeClientError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.response = {"Error": {"Code": code}}


class FakeDynamoClient:
    """In-memory fake of boto3 DynamoDB client supporting get/put/delete/update/transact."""

    def __init__(self) -> None:
        self.items: dict[tuple[str, str], dict[str, Any]] = {}

    @staticmethod
    def _key(key_dict: dict[str, Any]) -> tuple[str, str]:
        return key_dict["PK"]["S"], key_dict["SK"]["S"]

    def get_item(self, *, TableName: str, Key: dict[str, Any], **_: Any) -> dict[str, Any]:
        item = self.items.get(self._key(Key))
        return {"Item": dict(item)} if item else {}

    def put_item(self, *, TableName: str, Item: dict[str, Any], **_: Any) -> dict[str, Any]:
        self.items[self._key(Item)] = dict(Item)
        return {}

    def delete_item(self, *, TableName: str, Key: dict[str, Any], **_: Any) -> dict[str, Any]:
        self.items.pop(self._key(Key), None)
        return {}

    def update_item(
        self,
        *,
        TableName: str,
        Key: dict[str, Any],
        ConditionExpression: str | None = None,
        ExpressionAttributeValues: dict[str, Any] | None = None,
        **_: Any,
    ) -> dict[str, Any]:
        k = self._key(Key)
        if ConditionExpression == "attribute_exists(PK)" and k not in self.items:
            raise FakeClientError("ConditionalCheckFailedException")
        item = self.items.setdefault(k, dict(Key))
        if ExpressionAttributeValues:
            if ":h" in ExpressionAttributeValues:
                item["has_avatar"] = ExpressionAttributeValues[":h"]
            if ":u" in ExpressionAttributeValues:
                item["updated_at"] = ExpressionAttributeValues[":u"]
        return {}

    def transact_write_items(self, *, TransactItems: list[dict[str, Any]]) -> dict[str, Any]:
        for entry in TransactItems:
            put = entry["Put"]
            k = self._key(put["Item"])
            if put.get("ConditionExpression") == "attribute_not_exists(PK)" and k in self.items:
                raise FakeClientError("TransactionCanceledException")
        for entry in TransactItems:
            put = entry["Put"]
            self.items[self._key(put["Item"])] = dict(put["Item"])
        return {}


class FakeS3Client:
    """In-memory fake of boto3 S3 client."""

    def __init__(self) -> None:
        self.objects: dict[tuple[str, str], bytes] = {}

    def put_object(self, *, Bucket: str, Key: str, Body: bytes, **_: Any) -> dict[str, Any]:
        self.objects[(Bucket, Key)] = bytes(Body)
        return {}

    def get_object(self, *, Bucket: str, Key: str) -> dict[str, Any]:
        data = self.objects.get((Bucket, Key))
        if data is None:
            raise FakeClientError("NoSuchKey")
        return {"Body": io.BytesIO(data)}

    def delete_object(self, *, Bucket: str, Key: str) -> dict[str, Any]:
        self.objects.pop((Bucket, Key), None)
        return {}


def test_aws_local_store_survives_container_restart_and_enforces_auth():
    ddb, s3 = FakeDynamoClient(), FakeS3Client()
    store1 = AwsLocalStore(table_name="tbl", bucket_name="bkt", ddb_client=ddb, s3_client=s3)

    reg = store1.register(
        name="Marwan",
        email="Marwan@Example.com ",
        password="secret-password",
        avatar_base64="data:image/png;base64," + ("A" * 600_000),  # > 400KB DynamoDB limit!
    )
    uid = reg["user_id"]
    assert reg["email"] == "marwan@example.com"
    assert reg["state"] == {}

    # Duplicate email -> EmailExistsError
    with pytest.raises(EmailExistsError):
        store1.register(name="Other", email="marwan@example.com", password="123")

    store1.save_state(uid, {"xp": 250, "streak": 5, "goals": [{"id": "g1", "title": "AWS"}]})

    # Simulate cold start / brand-new Lambda container attached to same AWS DynamoDB + S3
    store2 = AwsLocalStore(table_name="tbl", bucket_name="bkt", ddb_client=ddb, s3_client=s3)
    logged_in = store2.login(email="marwan@example.com", password="secret-password")
    assert logged_in["user_id"] == uid
    assert logged_in["state"] == {"xp": 250, "streak": 5, "goals": [{"id": "g1", "title": "AWS"}]}
    assert logged_in["avatar_base64"].startswith("data:image/png;base64,")

    # Update & clear avatar
    store2.update_avatar(uid, None)
    assert store2.get_state(uid)["avatar_base64"] is None

    # Wrong password & unknown user errors
    with pytest.raises(InvalidPasswordError):
        store2.login(email="marwan@example.com", password="wrong")
    with pytest.raises(AccountNotFoundError):
        store2.login(email="nobody@example.com", password="x")
    with pytest.raises(AccountNotFoundError):
        store2.get_state("u-missing")


def test_aws_local_store_wires_cleanly_into_fastapi_local_routes():
    from tests.fakes import FakeEmbedder, InMemoryChunkStore
    from tests.fake_llm import FakeLLM
    from dawem_ai.api.services import Services
    from dawem_ai.ingestion import IndexingService
    from dawem_ai.pipelines import PlanPipeline, QuizPipeline
    from dawem_ai.retrieval import Retriever

    ddb, s3 = FakeDynamoClient(), FakeS3Client()
    mem = InMemoryChunkStore()
    emb = FakeEmbedder()
    llm = FakeLLM()
    retr = Retriever(mem, emb, top_k=4, relevance_threshold=0.0)
    svcs = Services(
        indexer=IndexingService(mem, emb),
        plans=PlanPipeline(retr, llm),
        quizzes=QuizPipeline(retr, llm),
    )
    app = create_app(svcs)
    app.state.local_store = AwsLocalStore(
        table_name="tbl", bucket_name="bkt", ddb_client=ddb, s3_client=s3
    )

    client = TestClient(app)
    r = client.post(
        "/local/auth/register",
        json={"name": "User", "email": "u@test.com", "password": "pw"},
    )
    assert r.status_code == 201
    uid = r.json()["user_id"]

    assert client.post(
        "/local/auth/register",
        json={"name": "User", "email": "u@test.com", "password": "pw"},
    ).status_code == 409

    assert client.put(f"/local/users/{uid}/state", json={"state": {"xp": 90}}).status_code == 200
    login = client.post("/local/auth/login", json={"email": "u@test.com", "password": "pw"})
    assert login.status_code == 200 and login.json()["state"] == {"xp": 90}


def test_aws_chunk_store_persists_queries_and_isolates_tenants():
    ddb, s3 = FakeDynamoClient(), FakeS3Client()
    store1 = AwsChunkStore(table_name="tbl", bucket_name="bkt", ddb_client=ddb, s3_client=s3)

    store1.add(
        [
            ChunkRecord(
                chunk_id="c1",
                user_id="u1",
                file_id="f1",
                file_name="aws.pdf",
                text="DynamoDB is serverless.",
                embedding=[1.0, 0.0],
                chunk_index=0,
                page_number=2,
            ),
            ChunkRecord(
                chunk_id="c2",
                user_id="u1",
                file_id="f1",
                file_name="aws.pdf",
                text="S3 stores objects durably.",
                embedding=[0.0, 1.0],
                chunk_index=1,
                page_number=5,
            ),
        ]
    )

    # New container instance reads from same AWS backends
    store2 = AwsChunkStore(table_name="tbl", bucket_name="bkt", ddb_client=ddb, s3_client=s3)
    assert store2.owns(user_id="u1", file_id="f1")
    assert not store2.owns(user_id="u2", file_id="f1")
    assert store2.is_claimed_by_other(user_id="u2", file_id="f1")
    assert not store2.is_claimed_by_other(user_id="u1", file_id="f1")

    # Tenant isolation: u2 gets 0 results even if asking for f1
    assert store2.query([1.0, 0.0], user_id="u2", file_ids=["f1"], top_k=5) == []

    hits = store2.query([0.9, 0.1], user_id="u1", file_ids=["f1"], top_k=2)
    assert [h.chunk_id for h in hits] == ["c1", "c2"]
    assert hits[0].page_number == 2

    store2.delete_file(user_id="u1", file_id="f1")
    assert not store2.owns(user_id="u1", file_id="f1")
    assert store2.query([1.0, 0.0], user_id="u1", file_ids=["f1"], top_k=2) == []
