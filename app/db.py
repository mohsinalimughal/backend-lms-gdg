"""Tiny database layer: plain SQL through psycopg 3.

Why plain SQL: the important rules (enrollment approval, seats, prerequisites) live
in Postgres functions, so the backend just calls them. One short connection per
request works well on Vercel with Supabase's transaction pooler (port 6543).
"""
from contextlib import contextmanager
from typing import Any, Iterator

import psycopg
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb

from .config import settings
from .errors import ApiError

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
    except psycopg.OperationalError as exc:
        raise ApiError(503, "database_unavailable", f"Could not connect to the database: {exc}") from exc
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
