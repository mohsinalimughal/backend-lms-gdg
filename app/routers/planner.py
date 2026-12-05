"""Module E: deadlines, weekly availability, study plans (deterministic engine)."""
from datetime import datetime, timezone
from uuid import UUID

from fastapi import APIRouter

from ..db import fetch_all, fetch_one, transaction
from ..deps import current_student_id, get_student, require_course_access
from ..errors import ApiError, not_found
from ..schemas import AvailabilityPut, DeadlineCreate, DeadlineUpdate, PlanItemUpdate, StudyPlanRequest
from ..services.planner import build_plan

router = APIRouter(prefix="/api", tags=["planner"])


# ---------- Deadlines ----------
@router.get("/deadlines")
def list_deadlines(include_past: bool = False, course_id: UUID | None = None):
    return fetch_all(
        """select * from v_student_deadlines
           where student_id = %s and (%s or due_at >= now())
             and (%s::uuid is null or course_id = %s::uuid)
           order by due_at""",
        (current_student_id(), include_past, str(course_id) if course_id else None, str(course_id) if course_id else None),
    )


@router.post("/deadlines", status_code=201)
def create_deadline(body: DeadlineCreate):
    sid = current_student_id()
    offering_id = None
    if body.course_id:
        require_course_access(sid, body.course_id)
        row = fetch_one(
            """select o.id from enrollments e join offerings o on o.id = e.offering_id
               where e.student_id = %s and o.course_id = %s and e.status = 'enrolled' limit 1""",
            (sid, str(body.course_id)))
        if not row:
            raise ApiError(400, "not_enrolled", "You can add deadlines only for courses you are taking now")
        offering_id = row["id"]
    return fetch_one(
        """insert into assessments (offering_id, student_id, type, title, instructions, topics, due_at,
                                    weight_percent, source)
           values (%s, %s, %s, %s, %s, %s, %s, %s, 'manual') returning *""",
        (offering_id, sid, body.type, body.title, body.instructions, body.topics, body.due_at, body.weight_percent),
    )


def _own_manual_deadline(deadline_id: UUID, sid: str) -> dict:
    row = fetch_one("select * from assessments where id = %s", (str(deadline_id),))
    if not row:
        raise not_found("Deadline")
    if str(row["student_id"]) != sid:
        raise ApiError(403, "read_only", "University (LMS) deadlines can't be changed here")
    return row


@router.patch("/deadlines/{deadline_id}")
def update_deadline(deadline_id: UUID, body: DeadlineUpdate):
    _own_manual_deadline(deadline_id, current_student_id())
    changes = body.model_dump(exclude_unset=True)
    if not changes:
        raise ApiError(400, "nothing_to_update", "Send at least one field")
    sets = ", ".join(f"{k} = %s" for k in changes)  # keys come from the Pydantic model, not the user
    return fetch_one(f"update assessments set {sets} where id = %s returning *", (*changes.values(), str(deadline_id)))


@router.delete("/deadlines/{deadline_id}", status_code=204)
def delete_deadline(deadline_id: UUID):
    _own_manual_deadline(deadline_id, current_student_id())
    fetch_one("delete from assessments where id = %s returning id", (str(deadline_id),))


# ---------- Availability ----------
@router.get("/availability")
def get_availability():
    return fetch_all(
        "select day_of_week, start_time, end_time from study_availability where student_id = %s order by day_of_week, start_time",
        (current_student_id(),))


@router.put("/availability")
def put_availability(body: AvailabilityPut):
    sid = current_student_id()
    with transaction() as conn:
        conn.execute("delete from study_availability where student_id = %s", (sid,))
        for s in body.slots:
            conn.execute(
                "insert into study_availability (student_id, day_of_week, start_time, end_time) values (%s, %s, %s, %s)",
                (sid, s.day_of_week, s.start_time, s.end_time))
    return get_availability()


# ---------- Study plans ----------
def _plan_with_items(plan_id: str) -> dict:
    plan = fetch_one("select * from study_plans where id = %s", (plan_id,))
    plan["items"] = fetch_all(
        """select i.*, c.code as course_code from study_plan_items i
           left join courses c on c.id = i.course_id where i.plan_id = %s order by i.starts_at""", (plan_id,))
    return plan


def _generate(body: StudyPlanRequest, parent: dict | None) -> dict:
    sid = current_student_id()
    student = get_student(sid)
    deadlines = fetch_all(
        "select * from v_student_deadlines where student_id = %s and due_at > now() order by due_at", (sid,))
    availability = fetch_all("select * from study_availability where student_id = %s", (sid,))
    done = {}
    if parent:
        for r in fetch_all(
                """select assessment_id, sum(estimated_minutes)::int as m from study_plan_items
                   where plan_id = %s and is_done and assessment_id is not null group by assessment_id""",
                (str(parent["id"]),)):
            done[str(r["assessment_id"])] = r["m"]

    result = build_plan(deadlines, availability, student["timezone"], datetime.now(timezone.utc),
                        body.starts_on, body.ends_on, body.block_minutes, done)
    if not deadlines:
        result["warnings"].insert(0, "No upcoming deadlines. Add one in the planner first.")

    with transaction() as conn:
        conn.execute("update study_plans set status = 'archived' where student_id = %s and status = 'active'", (sid,))
        plan = conn.execute(
            """insert into study_plans (student_id, title, starts_on, ends_on, version, parent_plan_id, request_notes)
               values (%s, %s, %s, %s, %s, %s, %s) returning id""",
            (sid, f"Study plan {result['starts_on']:%d %b} to {result['ends_on']:%d %b}",
             result["starts_on"], result["ends_on"], (parent["version"] + 1) if parent else 1,
             str(parent["id"]) if parent else None, body.notes)).fetchone()
        with conn.cursor() as cur:
            cur.executemany(
                """insert into study_plan_items (plan_id, assessment_id, course_id, title, starts_at, ends_at,
                                                 estimated_minutes, priority, reason, is_estimate)
                   values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                [(plan["id"], i["assessment_id"], i["course_id"], i["title"], i["starts_at"], i["ends_at"],
                  i["estimated_minutes"], i["priority"], i["reason"], i["is_estimate"]) for i in result["items"]])
    out = _plan_with_items(str(plan["id"]))
    out.update({"warnings": result["warnings"], "effort_note": result["effort_note"], "tasks": result["tasks"]})
    return out


@router.post("/study-plans", status_code=201)
def create_plan(body: StudyPlanRequest):
    return _generate(body, None)


@router.get("/study-plans/current")
def current_plan():
    row = fetch_one(
        "select id from study_plans where student_id = %s and status = 'active' order by created_at desc limit 1",
        (current_student_id(),))
    if not row:
        raise not_found("Active study plan")
    return _plan_with_items(str(row["id"]))


@router.get("/study-plans")
def plan_history():
    return fetch_all(
        """select id, title, starts_on, ends_on, status, version, parent_plan_id, created_at
           from study_plans where student_id = %s order by created_at desc""", (current_student_id(),))


@router.post("/study-plans/{plan_id}/revise", status_code=201)
def revise_plan(plan_id: UUID, body: StudyPlanRequest):
    parent = fetch_one("select * from study_plans where id = %s and student_id = %s",
                       (str(plan_id), current_student_id()))
    if not parent:
        raise not_found("Study plan")
    return _generate(body, parent)


@router.patch("/study-plans/items/{item_id}")
def update_plan_item(item_id: UUID, body: PlanItemUpdate):
    item = fetch_one(
        """select i.* from study_plan_items i join study_plans p on p.id = i.plan_id
           where i.id = %s and p.student_id = %s""", (str(item_id), current_student_id()))
    if not item:
        raise not_found("Plan item")
    changes = body.model_dump(exclude_unset=True)
    if not changes:
        raise ApiError(400, "nothing_to_update", "Send is_done, starts_at or ends_at")
    starts, ends = changes.get("starts_at", item["starts_at"]), changes.get("ends_at", item["ends_at"])
    if ends <= starts:
        raise ApiError(400, "invalid_time", "ends_at must be after starts_at")
    if "starts_at" in changes or "ends_at" in changes:
        changes["estimated_minutes"] = int((ends - starts).total_seconds() // 60)
    sets = ", ".join(f"{k} = %s" for k in changes)
    return fetch_one(f"update study_plan_items set {sets} where id = %s returning *", (*changes.values(), str(item_id)))
