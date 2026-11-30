"""AWS Lambda ASGI entrypoint for dawem-ai (Serverless Function URL + DynamoDB/S3)."""

from __future__ import annotations

import os

os.environ.setdefault("VERCEL", "1")
os.environ.setdefault("ACTIVE_LLM_PROVIDER", "auto")
os.environ.setdefault("EMBEDDER_BACKEND", "gemini")
os.environ.setdefault("CHUNK_STORE_BACKEND", "sqlite")
os.environ.setdefault("LOCAL_DB_PATH", "/tmp/dawem_local.db")
os.environ.setdefault("CHUNKS_DB_PATH", "/tmp/dawem_chunks.db")
os.environ.setdefault("DAWEM_CORS_ORIGINS", "*")

from mangum import Mangum  # noqa: E402

from dawem_ai.api.app import app  # noqa: E402
from dawem_ai.api.services import build_services_from_env  # noqa: E402
from dawem_ai.aws_storage import AwsLocalStore, build_aws_services_from_env  # noqa: E402

_use_aws_storage = (
    os.environ.get("STORAGE_BACKEND", "").strip().lower() == "aws"
    and bool(os.environ.get("DYNAMODB_TABLE") or os.environ.get("TABLE_NAME"))
    and bool(os.environ.get("FILES_BUCKET"))
)

if _use_aws_storage:
    app.state.local_store = AwsLocalStore.from_env()

_asgi_handler = Mangum(app, lifespan="off")


def handler(event, context):
    """Initialize services once per warm Lambda container, then dispatch via Mangum."""
    if getattr(app.state, "services", None) is None and not getattr(app.state, "startup_error", None):
        try:
            app.state.services = (
                build_aws_services_from_env() if _use_aws_storage else build_services_from_env()
            )
        except Exception as exc:
            app.state.startup_error = f"{type(exc).__name__}: {exc}"
    return _asgi_handler(event, context)
