"""Module C: upload PDF/PPTX, extract text with page/slide numbers, store chunks for search.

A document shows status "ready" only after its text was extracted and saved."""
import uuid
from uuid import UUID

from fastapi import APIRouter, File, Form, UploadFile

from ..config import settings
from ..db import Jsonb, execute, fetch_all, fetch_one, transaction, vector_literal
from ..deps import current_student_id, require_course_access
from ..errors import ApiError, not_found
from ..services import embeddings, extraction, storage

router = APIRouter(prefix="/api/documents", tags=["documents"])

DOC_COLUMNS = """id, course_id, title, file_type, status, error_message, size_bytes, page_count,
                 created_at, processed_at, notebooklm_status"""


def _get_doc(doc_id: UUID, sid: str) -> dict:
    doc = fetch_one(f"select {DOC_COLUMNS}, storage_path from documents where id = %s", (str(doc_id),))
    if not doc:
        raise not_found("Document")
    require_course_access(sid, doc["course_id"])  # 404 if the student can't see that course
    return doc


def process_document(doc_id: str, file_type: str, data: bytes) -> dict:
    """Extract -> chunk -> (embed) -> save. Marks the document ready or failed."""
    try:
        pages = extraction.extract_pages(file_type, data)
        if not pages:
            raise ApiError(422, "no_text_found",
                           "No text could be read from this file (it may be scanned images).")
        chunks = extraction.chunk_pages(pages)
        vectors = embeddings.embed_documents([c["content"] for c in chunks])
        with transaction() as conn:
            doc = fetch_one("select course_id from documents where id = %s", (doc_id,), conn=conn)
            conn.execute("delete from document_chunks where document_id = %s", (doc_id,))
            with conn.cursor() as cur:
                cur.executemany(
                    """insert into document_chunks (document_id, course_id, chunk_index, page_number,
                                                    slide_number, heading, content, embedding)
                       values (%s, %s, %s, %s, %s, %s, %s, %s::vector)""",
                    [(doc_id, doc["course_id"], c["chunk_index"], c["page_number"], c["slide_number"],
                      c["heading"], c["content"], vector_literal(vectors[i]) if vectors else None)
                     for i, c in enumerate(chunks)],
                )
            conn.execute(
                """update documents set status = 'ready', error_message = null, page_count = %s,
                          processed_at = now() where id = %s""",
                (len(pages), doc_id),
            )
        return {"chunks": len(chunks), "embedded": bool(vectors)}
    except ApiError as exc:
        execute("update documents set status = 'failed', error_message = %s where id = %s", (exc.message, doc_id))
        raise
    except Exception as exc:
        execute("update documents set status = 'failed', error_message = %s where id = %s",
                (f"Processing failed: {exc}", doc_id))
        raise ApiError(422, "processing_failed", f"Could not process this file: {exc}") from exc


@router.post("", status_code=201)
async def upload_document(course_id: UUID = Form(...), file: UploadFile = File(...), title: str | None = Form(None)):
    sid = current_student_id()
    require_course_access(sid, course_id)

    max_bytes = settings.max_upload_mb * 1024 * 1024
    data = await file.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise ApiError(413, "file_too_large", f"Files must be {settings.max_upload_mb} MB or smaller")
    if not data:
        raise ApiError(400, "empty_file", "The file is empty")
    file_type = extraction.detect_type(file.filename or "", data)

    doc_id = str(uuid.uuid4())
    path = f"{course_id}/{doc_id}.{file_type}"
    display = (title or file.filename or f"Document.{file_type}").strip()[:200]
    execute(
        """insert into documents (id, course_id, uploaded_by, title, file_type, storage_path, size_bytes, status)
           values (%s, %s, %s, %s, %s, %s, %s, 'processing')""",
        (doc_id, str(course_id), sid, display, file_type, path, len(data)),
    )
    try:
        storage.save(path, data, extraction.ALLOWED[file_type])
    except ApiError as exc:
        execute("update documents set status = 'failed', error_message = %s where id = %s", (exc.message, doc_id))
        raise
    result = process_document(doc_id, file_type, data)
    doc = fetch_one(f"select {DOC_COLUMNS} from documents where id = %s", (doc_id,))
    return {**doc, **result}


@router.get("")
def list_documents(course_id: UUID | None = None):
    sid = current_student_id()
    if course_id:
        require_course_access(sid, course_id)
    return fetch_all(
        f"""select {DOC_COLUMNS}, (select count(*)::int from document_chunks ch where ch.document_id = d.id) as chunk_count
            from documents d
            where d.course_id in (select o.course_id from enrollments e join offerings o on o.id = e.offering_id
                                  where e.student_id = %s and e.status in ('enrolled', 'completed'))
              and (%s::uuid is null or d.course_id = %s::uuid)
            order by d.created_at desc""",
        (sid, str(course_id) if course_id else None, str(course_id) if course_id else None),
    )


@router.get("/{doc_id}")
def get_document(doc_id: UUID):
    doc = _get_doc(doc_id, current_student_id())
    doc["chunk_count"] = fetch_one("select count(*)::int as n from document_chunks where document_id = %s",
                                   (str(doc_id),))["n"]
    path = doc.pop("storage_path")
    try:
        doc["download_url"] = storage.signed_url(path)
    except Exception:
        doc["download_url"] = None
    return doc


@router.post("/{doc_id}/reprocess")
def reprocess_document(doc_id: UUID):
    doc = _get_doc(doc_id, current_student_id())
    execute("update documents set status = 'processing' where id = %s", (str(doc_id),))
    result = process_document(str(doc_id), doc["file_type"], storage.load(doc["storage_path"]))
    return {**fetch_one(f"select {DOC_COLUMNS} from documents where id = %s", (str(doc_id),)), **result}


@router.delete("/{doc_id}", status_code=204)
def delete_document(doc_id: UUID):
    doc = _get_doc(doc_id, current_student_id())
    storage.remove(doc["storage_path"])
    execute("delete from documents where id = %s", (str(doc_id),))
