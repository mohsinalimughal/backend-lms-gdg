"""Tiny database layer: plain SQL through psycopg 3."""
import logging
from contextlib import contextmanager
from typing import Any, Iterator

import psycopg
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb

from .config import settings
from .errors import ApiError

log = logging.getLogger(__name__)

__all__ = ["connect", "transaction", "fetch_all", "fetch_one", "execute", "Jsonb", "vector_literal"]


@contextmanager
def connect() -> Iterator[psycopg.Connection]:
    if not settings.database_url:
        raise ApiError(503, "database_not_configured", "DATABASE_URL is not set on the server")
    try:
        conn = psycopg.connect(
            settings.database_url,
            autocommit=True,
            row_factory=dict_row,
            prepare_threshold=None,  # required for Supabase's transaction pooler
            connect_timeout=10,
        )
    except psycopg.Error as exc:
        # Never return the driver's message: it can contain parts of DATABASE_URL (password!)
        log.error("Database connection failed: %s", type(exc).__name__)
        raise ApiError(503, "database_unavailable",
                       "Could not connect to the database. Check DATABASE_URL in the server settings.") from exc
    try:
        yield conn
    finally:
        conn.close()


@contextmanager
def transaction() -> Iterator[psycopg.Connection]:
    """Everything inside runs as one transaction (all or nothing)."""
    with connect() as conn:
        with conn.transaction():
            yield conn


def fetch_all(sql: str, params: Any = None, conn: psycopg.Connection | None = None) -> list[dict]:
    if conn is not None:
        return conn.execute(sql, params).fetchall()
    with connect() as c:
        return c.execute(sql, params).fetchall()


def fetch_one(sql: str, params: Any = None, conn: psycopg.Connection | None = None) -> dict | None:
    if conn is not None:
        return conn.execute(sql, params).fetchone()
    with connect() as c:
        return c.execute(sql, params).fetchone()


def execute(sql: str, params: Any = None, conn: psycopg.Connection | None = None) -> None:
    if conn is not None:
        conn.execute(sql, params)
        return
    with connect() as c:
        c.execute(sql, params)


def vector_literal(values: list[float]) -> str:
    """pgvector text format, used with %s::vector"""
    return "[" + ",".join(f"{v:.7f}" for v in values) + "]"
