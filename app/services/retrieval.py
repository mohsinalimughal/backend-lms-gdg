"""Find the course passages that best match a question (only inside ONE course,
so answers never mix courses). Semantic search when embeddings exist, else keyword."""
from ..db import fetch_all, vector_literal
from . import embeddings


def search(course_id: str, query: str, k: int = 6) -> list[dict]:
    rows: list[dict] = []
    if embeddings.available():
        vec = embeddings.embed_query(query)
        if vec:
            rows = fetch_all(
                "select * from match_document_chunks(%s::vector, %s, %s)",
                (vector_literal(vec), course_id, k),
            )
            rows = [r for r in rows if r["similarity"] is not None and r["similarity"] > 0.3]
    if not rows:  # keyword search: all words first, then any word (ranked by how many match)
        rows = fetch_all("select * from search_document_chunks_text(%s, %s, %s)", (course_id, query, k))
    if not rows:
        words = [w.strip("?.,!;:()\"'") for w in query.split()]
        any_words = " or ".join(w for w in words if len(w) > 2)
        if any_words:
            rows = fetch_all("select * from search_document_chunks_text(%s, %s, %s)", (course_id, any_words, k))
    if not rows:  # last resort: any words in common
        words = [w for w in query.lower().split() if len(w) > 3][:6]
        if words:
            rows = fetch_all(
                """select ch.id as chunk_id, d.id as document_id, d.title as document_title,
                          ch.page_number, ch.slide_number, ch.heading, ch.content
                   from document_chunks ch join documents d on d.id = ch.document_id
                   where ch.course_id = %s and d.status = 'ready'
                     and lower(ch.content) like any(%s)
                   limit %s""",
                (course_id, [f"%{w}%" for w in words], k),
            )
    return [
        {
            "chunk_id": r["chunk_id"],
            "document_id": r["document_id"],
            "document_title": r["document_title"],
            "page_number": r["page_number"],
            "slide_number": r["slide_number"],
            "heading": r.get("heading"),
            "content": r["content"],
        }
        for r in rows
    ]


def citation_of(passage: dict) -> dict:
    return {k: passage[k] for k in ("chunk_id", "document_id", "document_title", "page_number", "slide_number")}


def ref_label(passage: dict) -> str:
    if passage.get("page_number"):
        return f"{passage['document_title']}, page {passage['page_number']}"
    if passage.get("slide_number"):
        return f"{passage['document_title']}, slide {passage['slide_number']}"
    return passage["document_title"]
