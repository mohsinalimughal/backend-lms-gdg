"""Module G: university FAQ. Answers come only from stored FAQ entries; otherwise
the student is told the answer can't be verified (no made-up policies)."""
from fastapi import APIRouter

from ..db import fetch_all
from ..deps import current_student_id, get_student
from ..schemas import FaqAsk

router = APIRouter(prefix="/api/faqs", tags=["faq"])


@router.get("")
def list_faqs(category: str | None = None):
    inst = get_student(current_student_id())["institution_id"]
    return fetch_all(
        """select id, category, question, answer, source_url, updated_at from faqs
           where institution_id = %s and (%s::text is null or category = %s) order by category, question""",
        (inst, category, category))


@router.post("/ask")
def ask(body: FaqAsk):
    inst = get_student(current_student_id())["institution_id"]
    rows = fetch_all(
        """select id, category, question, answer, source_url,
                  ts_rank(to_tsvector('english', question || ' ' || answer), q) as rank
           from faqs, websearch_to_tsquery('english', %s) q
           where institution_id = %s and to_tsvector('english', question || ' ' || answer) @@ q
           order by rank desc limit 3""",
        (body.question, inst))
    if not rows:  # retry with OR between words, for natural questions
        words = " or ".join(w for w in body.question.replace("?", " ").split() if len(w) > 3)
        if words:
            rows = fetch_all(
                """select id, category, question, answer, source_url,
                          ts_rank(to_tsvector('english', question || ' ' || answer), q) as rank
                   from faqs, websearch_to_tsquery('english', %s) q
                   where institution_id = %s and to_tsvector('english', question || ' ' || answer) @@ q
                   order by rank desc limit 3""",
                (words, inst))
    if not rows:
        return {"found": False,
                "answer": "I can't verify this from the university's official information. "
                          "Please check with the registrar or your course coordinator.",
                "sources": []}
    best = rows[0]
    return {"found": True, "answer": best["answer"],
            "sources": [{"faq_id": r["id"], "question": r["question"], "category": r["category"],
                         "source_url": r["source_url"]} for r in rows]}
