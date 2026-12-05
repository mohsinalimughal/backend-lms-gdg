"""File storage for uploaded course documents.

STORAGE_MODE=supabase (default): private Supabase Storage bucket "course-documents".
STORAGE_MODE=local: files go to LOCAL_STORAGE_DIR (for local testing without Supabase).
"""
from functools import lru_cache
from pathlib import Path

from ..config import settings
from ..errors import ApiError


@lru_cache(maxsize=1)
def _bucket():
    if not (settings.supabase_url and settings.supabase_service_role_key):
        raise ApiError(503, "storage_not_configured", "SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY are not set")
    from storage3 import SyncStorageClient

    key = settings.supabase_service_role_key
    client = SyncStorageClient(
        f"{settings.supabase_url.rstrip('/')}/storage/v1",
        {"apikey": key, "Authorization": f"Bearer {key}"},
    )
    return client.from_(settings.storage_bucket)


def _local_path(path: str) -> Path:
    p = (Path(settings.local_storage_dir) / path).resolve()
    if not str(p).startswith(str(Path(settings.local_storage_dir).resolve())):
        raise ApiError(400, "bad_path", "Invalid storage path")
    return p


def save(path: str, data: bytes, content_type: str) -> None:
    if settings.storage_mode == "local":
        p = _local_path(path)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        return
    try:
        _bucket().upload(path, data, {"content-type": content_type, "upsert": "true"})
    except ApiError:
        raise
    except Exception as exc:  # storage3 raises its own error types
        raise ApiError(502, "storage_upload_failed", f"Could not store the file: {exc}") from exc


def load(path: str) -> bytes:
    if settings.storage_mode == "local":
        return _local_path(path).read_bytes()
    return _bucket().download(path)


def remove(path: str) -> None:
    if settings.storage_mode == "local":
        p = _local_path(path)
        if p.exists():
            p.unlink()
        return
    try:
        _bucket().remove([path])
    except Exception:  # a missing file should not block deleting the record
        pass


def signed_url(path: str, expires_in: int = 600) -> str | None:
    if settings.storage_mode == "local":
        return None
    res = _bucket().create_signed_url(path, expires_in)
    if isinstance(res, dict):
        return res.get("signedURL") or res.get("signedUrl") or res.get("signed_url")
    return getattr(res, "signed_url", None) or getattr(res, "signedURL", None)
