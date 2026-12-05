"""NotebookLM endpoints. They only report "synced" when NotebookLM actually accepted
the notebook / files; otherwise they say "not configured" or show the real error."""
from uuid import UUID

from fastapi import APIRouter

from ..adapters.notebooklm import get_notebooklm
from ..db import execute, fetch_all, fetch_one
from ..deps import current_student_id, require_course_access
from ..errors import ApiError
from ..services import extraction, storage

router = APIRouter(prefix="/api", tags=["notebooklm"])


@router.get("/notebooklm/status")
def status():
    return get_notebooklm().status()


@router.post("/courses/{course_id}/notebook/sync")
def sync_course(course_id: UUID):
    course = require_course_access(current_student_id(), course_id)
    nlm = get_notebooklm()
    if not nlm.enabled:
        return {**nlm.status(), "status": "not_connected"}
    cid = str(course_id)
    execute("""insert into course_notebooks (course_id, status) values (%s, 'syncing')
               on conflict (course_id) do update set status = 'syncing', last_error = null""", (cid,))
    try:
        nb = fetch_one("select * from course_notebooks where course_id = %s", (cid,))
        notebook_id = nb["notebook_name"].rsplit("/", 1)[-1] if nb["notebook_name"] else None
        if not notebook_id:
            created = nlm.create_notebook(f"{course['code']} {course['title']}")
            notebook_id = created["notebookId"]
            execute("update course_notebooks set notebook_name = %s, notebook_url = %s where course_id = %s",
                    (created.get("name"), nlm.notebook_url(notebook_id), cid))
        results = []
        for d in fetch_all("""select id, title, file_type, storage_path from documents
                              where course_id = %s and status = 'ready' and notebooklm_source_name is null""", (cid,)):
            res = nlm.upload_source(notebook_id, d["title"], extraction.ALLOWED[d["file_type"]], storage.load(d["storage_path"]))
            source_id = (res.get("sourceId") or {}).get("id")
            execute("update documents set notebooklm_source_name = %s, notebooklm_status = %s where id = %s",
                    (source_id, "uploaded" if source_id else "unknown_response", d["id"]))
            results.append({"document_id": d["id"], "source_id": source_id})
        execute("update course_notebooks set status = 'synced', last_synced_at = now() where course_id = %s", (cid,))
    except ApiError as exc:
        execute("update course_notebooks set status = 'failed', last_error = %s where course_id = %s", (exc.message, cid))
        raise
    return {"status": "synced", "notebook": fetch_one("select * from course_notebooks where course_id = %s", (cid,)),
            "uploaded": results}


@router.post("/courses/{course_id}/notebook/audio-overview")
def audio_overview(course_id: UUID, focus: str | None = None):
    require_course_access(current_student_id(), course_id)
    nlm = get_notebooklm()
    if not nlm.enabled:
        return {**nlm.status(), "status": "not_connected"}
    nb = fetch_one("select * from course_notebooks where course_id = %s and status = 'synced'", (str(course_id),))
    if not nb:
        raise ApiError(409, "notebook_not_synced", "Sync the course notebook first")
    res = nlm.create_audio_overview(nb["notebook_name"].rsplit("/", 1)[-1], focus)
    execute("update course_notebooks set audio_overview_status = %s where course_id = %s",
            ("requested", str(course_id)))
    return {"status": "requested", "response": res,
            "note": "NotebookLM takes a few minutes to generate it. Open the notebook link to listen."}
