"""SQLite persistence for local/demo accounts and per-user app state."""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from typing import Any

from fastapi import APIRouter, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

__all__ = ["LocalStore", "local_router"]

local_router = APIRouter(prefix="/local")


def _utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _hash_password(password: str, salt: bytes | None = None) -> str:
    salt_bytes = salt if salt is not None else os.urandom(16)
    if hasattr(hashlib, "scrypt"):
        try:
            digest = hashlib.scrypt(password.encode("utf-8"), salt=salt_bytes, n=16384, r=8, p=1)
            return f"{salt_bytes.hex()}:{digest.hex()}"
        except (ValueError, AttributeError):
            pass
    digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt_bytes, 100_000)
    return f"pbkdf2:{salt_bytes.hex()}:{digest.hex()}"


def _verify_password(password: str, stored: str) -> bool:
    try:
        if stored.startswith("pbkdf2:"):
            _, salt_hex, hash_hex = stored.split(":", 2)
            expected = bytes.fromhex(hash_hex)
            actual = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), bytes.fromhex(salt_hex), 100_000)
            return hmac.compare_digest(actual, expected)
        salt_hex, hash_hex = stored.split(":", 1)
        expected = bytes.fromhex(hash_hex)
        actual = hashlib.scrypt(
            password.encode("utf-8"), salt=bytes.fromhex(salt_hex), n=16384, r=8, p=1
        )
        return hmac.compare_digest(actual, expected)
    except (ValueError, TypeError, AttributeError):
        return False


class RegisterPayload(BaseModel):
    name: str = Field(..., min_length=1, max_length=120)
    email: str = Field(..., min_length=3, max_length=254)
    password: str = Field(..., min_length=1, max_length=256)
    avatar_base64: str | None = Field(default=None, max_length=2_500_000)


class LoginPayload(BaseModel):
    email: str = Field(..., min_length=3, max_length=254)
    password: str = Field(..., min_length=1, max_length=256)


class StatePayload(BaseModel):
    state: dict[str, Any] = Field(default_factory=dict)


class AvatarPayload(BaseModel):
    avatar_base64: str | None = Field(default=None, max_length=2_500_000)


class EmailExistsError(Exception):
    pass


class AccountNotFoundError(Exception):
    pass


class InvalidPasswordError(Exception):
    pass


class LocalStore:
    """Thread-safe SQLite store for local user accounts and per-user app data."""

    def __init__(self, db_path: str = "./.dawem_local.db") -> None:
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(db_path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.execute("PRAGMA foreign_keys = ON")
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS users (
                    user_id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    email TEXT UNIQUE NOT NULL,
                    password_hash TEXT NOT NULL,
                    avatar_base64 TEXT,
                    created_at TEXT NOT NULL
                )
                """
            )
            try:
                self._conn.execute("ALTER TABLE users ADD COLUMN avatar_base64 TEXT")
            except sqlite3.OperationalError:
                pass
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS user_state (
                    user_id TEXT PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE,
                    state_json TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                )
                """
            )
            self._conn.commit()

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

        with self._lock:
            existing = self._conn.execute(
                "SELECT 1 FROM users WHERE email = ?", (normalized,)
            ).fetchone()
            if existing is not None:
                raise EmailExistsError()

            self._conn.execute(
                "INSERT INTO users (user_id, name, email, password_hash, avatar_base64, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                (user_id, clean_name, normalized, pw_hash, clean_avatar, now),
            )
            self._conn.execute(
                "INSERT INTO user_state (user_id, state_json, updated_at) VALUES (?, ?, ?)",
                (user_id, "{}", now),
            )
            self._conn.commit()

        return {
            "user_id": user_id,
            "name": clean_name,
            "email": normalized,
            "avatar_base64": clean_avatar,
            "state": {},
        }

    def login(self, *, email: str, password: str) -> dict[str, Any]:
        normalized = email.strip().lower()
        with self._lock:
            row = self._conn.execute(
                "SELECT user_id, name, email, password_hash, avatar_base64 FROM users WHERE email = ?",
                (normalized,),
            ).fetchone()
            if row is None:
                raise AccountNotFoundError()
            if not _verify_password(password, row["password_hash"]):
                raise InvalidPasswordError()

            state_row = self._conn.execute(
                "SELECT state_json FROM user_state WHERE user_id = ?",
                (row["user_id"],),
            ).fetchone()
            state = json.loads(state_row["state_json"]) if state_row else {}

        return {
            "user_id": row["user_id"],
            "name": row["name"],
            "email": row["email"],
            "avatar_base64": row["avatar_base64"],
            "state": state,
        }

    def get_state(self, user_id: str) -> dict[str, Any]:
        with self._lock:
            user = self._conn.execute(
                "SELECT avatar_base64 FROM users WHERE user_id = ?", (user_id,)
            ).fetchone()
            if user is None:
                raise AccountNotFoundError()
            row = self._conn.execute(
                "SELECT state_json FROM user_state WHERE user_id = ?", (user_id,)
            ).fetchone()
            state = json.loads(row["state_json"]) if row else {}
            return {"state": state, "avatar_base64": user["avatar_base64"]}

    def update_avatar(self, user_id: str, avatar_base64: str | None) -> None:
        clean_avatar = avatar_base64.strip() if avatar_base64 and avatar_base64.strip() else None
        with self._lock:
            cur = self._conn.execute(
                "UPDATE users SET avatar_base64 = ? WHERE user_id = ?",
                (clean_avatar, user_id),
            )
            if cur.rowcount == 0:
                raise AccountNotFoundError()
            self._conn.commit()

    def save_state(self, user_id: str, state: dict[str, Any]) -> None:
        now = _utc_now()
        encoded = json.dumps(state)
        with self._lock:
            user = self._conn.execute(
                "SELECT 1 FROM users WHERE user_id = ?", (user_id,)
            ).fetchone()
            if user is None:
                raise AccountNotFoundError()
            self._conn.execute(
                """
                INSERT INTO user_state (user_id, state_json, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(user_id) DO UPDATE SET state_json = excluded.state_json, updated_at = excluded.updated_at
                """,
                (user_id, encoded, now),
            )
            self._conn.commit()


def _store(request: Request) -> LocalStore:
    return request.app.state.local_store


@local_router.post("/auth/register", status_code=201)
async def local_register(request: Request, body: RegisterPayload):
    try:
        return _store(request).register(
            name=body.name,
            email=body.email,
            password=body.password,
            avatar_base64=body.avatar_base64,
        )
    except EmailExistsError:
        return JSONResponse(
            status_code=409,
            content={"code": "email_exists", "detail": "An account with this email already exists. Please log in."},
        )
    except ValueError as exc:
        return JSONResponse(status_code=400, content={"code": "invalid_request", "detail": str(exc)})


@local_router.post("/auth/login")
async def local_login(request: Request, body: LoginPayload):
    try:
        return _store(request).login(email=body.email, password=body.password)
    except AccountNotFoundError:
        return JSONResponse(
            status_code=401,
            content={"code": "account_not_found", "detail": "Account not found. Please sign up first!"},
        )
    except InvalidPasswordError:
        return JSONResponse(
            status_code=401,
            content={"code": "invalid_password", "detail": "Incorrect password."},
        )


@local_router.get("/users/{user_id}/state")
async def local_get_state(request: Request, user_id: str):
    try:
        return _store(request).get_state(user_id)
    except AccountNotFoundError:
        return JSONResponse(status_code=404, content={"code": "account_not_found", "detail": "Account not found."})


@local_router.put("/users/{user_id}/avatar")
async def local_update_avatar(request: Request, user_id: str, body: AvatarPayload):
    try:
        _store(request).update_avatar(user_id, body.avatar_base64)
        return {"status": "ok"}
    except AccountNotFoundError:
        return JSONResponse(status_code=404, content={"code": "account_not_found", "detail": "Account not found."})


@local_router.put("/users/{user_id}/state")
async def local_save_state(request: Request, user_id: str, body: StatePayload):
    try:
        _store(request).save_state(user_id, body.state)
        return {"status": "ok"}
    except AccountNotFoundError:
        return JSONResponse(status_code=404, content={"code": "account_not_found", "detail": "Account not found."})
