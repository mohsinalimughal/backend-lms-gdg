"""Module F: catalog, recommendations, approval-gated enrollment through the mock LMS.

The real rules run inside Postgres functions (validate / approve / submit), so neither
the frontend nor an AI agent can skip approval, prerequisites, clashes or seat checks."""
from uuid import UUID

import psycopg
from fastapi import APIRouter, Header

from ..db import fetch_all, fetch_one, transaction
from ..deps import current_student_id, get_student
from ..errors import ApiError, not_found
from ..schemas import ProposalCreate, ProposalItemsPut, RecommendationRequest
from ..services.recommendations import recommend

router = APIRouter(prefix="/api", tags=["enrollment"])


def _default_semester(sid: str) -> str:
    row = fetch_one(
        """select sem.id from semesters sem join students s on s.institution_id = sem.institution_id
           where s.id = %s and not sem.is_current and sem.starts_on > now()::date
           order by (sem.enrollment_opens_at <= now() and now() <= sem.enrollment_closes_at) desc nulls last,
                    sem.starts_on limit 1""", (sid,))
    if not row:
        raise ApiError(404, "no_upcoming_semester", "No upcoming semester is open for enrollment")
    return str(row["id"])


@router.get("/semesters")
def semesters():
    sid = current_student_id()
    return fetch_all(
        """select sem.id, sem.code, sem.name, sem.starts_on, sem.ends_on, sem.is_current,
                  sem.enrollment_opens_at, sem.enrollment_closes_at,
                  coalesce(now() between sem.enrollment_opens_at and sem.enrollment_closes_at, false) as enrollment_open
           from semesters sem join students s on s.institution_id = sem.institution_id
           where s.id = %s order by sem.starts_on""", (sid,))


def _catalog(sid: str, semester_id: str) -> list[dict]:
    return fetch_all(
        """select c.*, check_course_eligibility(%s, c.course_id) as eligibility
           from v_course_catalog c join students s on s.id = %s
           join semesters sem on sem.id = c.semester_id and sem.institution_id = s.institution_id
           where c.semester_id = %s order by c.course_code, c.section""",
        (sid, sid, semester_id))


@router.get("/catalog")
def catalog(semester_id: UUID | None = None):
    sid = current_student_id()
    return _catalog(sid, str(semester_id) if semester_id else _default_semester(sid))


@router.post("/enrollment/recommendations")
def recommendations(body: RecommendationRequest):
    sid = current_student_id()
    sem = str(body.semester_id) if body.semester_id else _default_semester(sid)
    limit = body.max_credits or get_student(sid)["max_credits_per_semester"]
    result = recommend(_catalog(sid, sem), body.interests, limit)
    result["semester_id"] = sem
    result["note"] = "Recommendations use the university's catalog and your record. Nothing is enrolled until you approve."
    return result


# ---------- Proposals ----------
def _own_proposal(proposal_id: UUID | str, sid: str) -> dict:
    p = fetch_one("select * from enrollment_proposals where id = %s and student_id = %s", (str(proposal_id), sid))
    if not p:
        raise not_found("Proposal")
    return p


def _proposal_detail(proposal_id: str) -> dict:
    p = fetch_one("select * from enrollment_proposals where id = %s", (proposal_id,))
    p["items"] = fetch_all(
        """select i.id, i.offering_id, i.reason, i.result, i.result_message,
                  c.code as course_code, c.title as course_title, c.credits, o.section, o.instructor
           from enrollment_proposal_items i join offerings o on o.id = i.offering_id
           join courses c on c.id = o.course_id where i.proposal_id = %s order by c.code""", (proposal_id,))
    p["latest_request"] = fetch_one(
        """select id, status, external_transaction_id, response, submitted_at, completed_at
           from enrollment_requests where proposal_id = %s order by submitted_at desc limit 1""", (proposal_id,))
    p["can_approve"] = p["status"] == "validated"
    p["can_submit"] = p["status"] == "approved"
    return p


def _db_rule_error(exc: psycopg.Error) -> ApiError:
    msg = exc.diag.message_primary if getattr(exc, "diag", None) else str(exc)
    return ApiError(409, "rule_violation", msg or "The request breaks an enrollment rule")


@router.post("/enrollment/proposals", status_code=201)
def create_proposal(body: ProposalCreate):
    sid = current_student_id()
    with transaction() as conn:
        p = conn.execute(
            "insert into enrollment_proposals (student_id, semester_id, created_by) values (%s, %s, %s) returning id",
            (sid, str(body.semester_id), body.created_by)).fetchone()
        for it in body.items:
            conn.execute(
                "insert into enrollment_proposal_items (proposal_id, offering_id, reason) values (%s, %s, %s) on conflict do nothing",
                (p["id"], str(it.offering_id), it.reason))
    pid = str(p["id"])
    fetch_one("select validate_enrollment_proposal(%s) as v", (pid,))
    return _proposal_detail(pid)


@router.get("/enrollment/proposals")
def list_proposals():
    return fetch_all(
        """select id, semester_id, status, total_credits, created_by, created_at, updated_at
           from enrollment_proposals where student_id = %s order by created_at desc""", (current_student_id(),))


@router.get("/enrollment/proposals/{proposal_id}")
def get_proposal(proposal_id: UUID):
    _own_proposal(proposal_id, current_student_id())
    return _proposal_detail(str(proposal_id))


@router.put("/enrollment/proposals/{proposal_id}/items")
def replace_items(proposal_id: UUID, body: ProposalItemsPut):
    """Changing the list resets the proposal to draft: any earlier approval stops counting."""
    _own_proposal(proposal_id, current_student_id())
    try:
        with transaction() as conn:
            conn.execute("delete from enrollment_proposal_items where proposal_id = %s", (str(proposal_id),))
            for it in body.items:
                conn.execute(
                    "insert into enrollment_proposal_items (proposal_id, offering_id, reason) values (%s, %s, %s) on conflict do nothing",
                    (str(proposal_id), str(it.offering_id), it.reason))
    except psycopg.errors.RaiseException as exc:
        raise _db_rule_error(exc) from exc
    return _proposal_detail(str(proposal_id))


@router.post("/enrollment/proposals/{proposal_id}/validate")
def validate(proposal_id: UUID):
    _own_proposal(proposal_id, current_student_id())
    try:
        result = fetch_one("select validate_enrollment_proposal(%s) as v", (str(proposal_id),))["v"]
    except psycopg.errors.RaiseException as exc:
        raise _db_rule_error(exc) from exc
    return {"validation": result, "proposal": _proposal_detail(str(proposal_id))}


@router.post("/enrollment/proposals/{proposal_id}/approve")
def approve(proposal_id: UUID):
    sid = current_student_id()
    _own_proposal(proposal_id, sid)
    result = fetch_one("select approve_enrollment_proposal(%s, %s) as r", (str(proposal_id), sid))["r"]
    if not result.get("ok"):
        raise ApiError(409, "not_approvable", result.get("reason", "Proposal can't be approved"))
    return {"approval": result, "proposal": _proposal_detail(str(proposal_id))}


@router.post("/enrollment/proposals/{proposal_id}/submit")
def submit(proposal_id: UUID, idempotency_key: str | None = Header(default=None, alias="Idempotency-Key")):
    """Send the approved list to the (mock) university registration system.
    The frontend must send a unique Idempotency-Key header (e.g. crypto.randomUUID())
    so a double click never enrolls twice."""
    sid = current_student_id()
    _own_proposal(proposal_id, sid)
    if not idempotency_key or len(idempotency_key) > 100:
        raise ApiError(400, "idempotency_key_required", "Send a unique Idempotency-Key header")
    try:
        result = fetch_one("select submit_enrollment_proposal(%s, %s, %s) as r",
                           (str(proposal_id), sid, idempotency_key))["r"]
    except psycopg.errors.RaiseException as exc:
        raise _db_rule_error(exc) from exc
    if result.get("status") == "blocked":
        raise ApiError(409, "approval_required", result.get("reason", "Approve the exact course list first"))
    return {"result": result, "proposal": _proposal_detail(str(proposal_id)),
            "connector": "mock", "label": "Simulated university registration (demo)"}
