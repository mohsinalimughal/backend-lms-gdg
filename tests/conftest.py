"""Test setup: builds a fresh local Postgres database from the real schema file
(supabase/campuspilot_full_schema.sql) and runs the API against it.

Needs a local Postgres 16 with pgvector. Set TEST_ADMIN_DSN if yours differs:
  TEST_ADMIN_DSN=postgresql://postgres:pg@localhost:5432/postgres
"""
import os
import uuid
from pathlib import Path

import psycopg
import pytest

ADMIN_DSN = os.getenv("TEST_ADMIN_DSN", "postgresql://postgres:pg@localhost:5432/postgres")
SCHEMA = Path(__file__).resolve().parents[1] / "supabase" / "campuspilot_full_schema.sql"
DB_NAME = f"campuspilot_test_{uuid.uuid4().hex[:8]}"

# Supabase objects that don't exist in plain Postgres
SUPABASE_STUBS = """
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema if not exists storage;
create table if not exists storage.buckets (id text primary key, name text, public bool,
  file_size_limit bigint, allowed_mime_types text[]);
"""


def pytest_configure(config):
    with psycopg.connect(ADMIN_DSN, autocommit=True) as conn:
        conn.execute(f'create database "{DB_NAME}"')
        conn.execute(f'alter database "{DB_NAME}" set search_path = "$user", public, extensions')
    test_dsn = ADMIN_DSN.rsplit("/", 1)[0] + "/" + DB_NAME
    with psycopg.connect(test_dsn, autocommit=True) as conn:
        conn.execute(SUPABASE_STUBS)
    with psycopg.connect(test_dsn, autocommit=True) as conn:
        conn.execute(SCHEMA.read_text())

    os.environ.update({
        "DATABASE_URL": test_dsn,
        "STORAGE_MODE": "local",
        "LOCAL_STORAGE_DIR": f"/tmp/{DB_NAME}",
        "GEMINI_API_KEY": "",
        "AGENT_MODULE": "",
        "NOTEBOOKLM_PROJECT_NUMBER": "",
    })


def pytest_unconfigure(config):
    with psycopg.connect(ADMIN_DSN, autocommit=True) as conn:
        conn.execute(f'drop database if exists "{DB_NAME}" with (force)')


@pytest.fixture(scope="session")
def client():
    from fastapi.testclient import TestClient

    from app.main import app

    return TestClient(app)


@pytest.fixture(scope="session")
def ids():
    return {
        "student": "00000000-0000-0000-0000-000000000001",
        "cs201": "00000000-0000-0000-0000-0000000000c1",
        "cs210": "00000000-0000-0000-0000-0000000000c2",
        "cs301": "00000000-0000-0000-0000-0000000000d5",
        "spring27": "00000000-0000-0000-0000-0000000000f2",
        "cs220_a": "00000000-0000-0000-0000-00000000e021",
        "mth201_a": "00000000-0000-0000-0000-00000000e022",
        "cs230_full": "00000000-0000-0000-0000-00000000e023",
        "cs240_clash": "00000000-0000-0000-0000-00000000e024",
        "cs301_a": "00000000-0000-0000-0000-00000000e025",
    }


def make_pdf(pages: list[str]) -> bytes:
    """Minimal valid PDF with one line of text per page (no extra libraries)."""
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", None, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    kids = []
    for text in pages:
        safe = text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
        stream = f"BT /F1 12 Tf 72 720 Td ({safe}) Tj ET"
        objs.append(f"<< /Length {len(stream)} >>\nstream\n{stream}\nendstream")
        content_no = len(objs)
        objs.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents {content_no} 0 R "
                    f"/Resources << /Font << /F1 3 0 R >> >> >>")
        kids.append(f"{len(objs)} 0 R")
    objs[1] = f"<< /Type /Pages /Kids [{' '.join(kids)}] /Count {len(kids)} >>"
    out = b"%PDF-1.4\n"
    offsets = []
    for i, o in enumerate(objs, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n{o}\nendobj\n".encode()
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    out += "".join(f"{off:010d} 00000 n \n" for off in offsets).encode()
    out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF".encode()
    return out


def make_pptx(slides: list[tuple[str, str]]) -> bytes:
    import io

    from pptx import Presentation

    prs = Presentation()
    for title, body in slides:
        s = prs.slides.add_slide(prs.slide_layouts[1])
        s.shapes.title.text = title
        s.placeholders[1].text = body
    buf = io.BytesIO()
    prs.save(buf)
    return buf.getvalue()
