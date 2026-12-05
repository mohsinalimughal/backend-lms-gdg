"""Module A: health, profile, dashboard, courses."""
from uuid import UUID

from fastapi import APIRouter

from ..adapters.agents import get_agent
from ..adapters.notebooklm import get_notebooklm
from ..config import settings
from ..db import fetch_all, fetch_one
from ..deps import current_student_id, get_student, require_course_access
from ..services import embeddings

router = APIRouter(prefix="/api", tags=["dashboard"])


@router.get("/health")
def health():
    db = "ok"
    try:
        fetch_one("select 1 as ok")
    except Exception as exc:  # report, don't crash; never show connection details
        db = "error: " + getattr(exc, "code", type(exc).__name__)
    agent = get_agent()
    return {
        "database": db,
        "storage_mode": settings.storage_mode,
        "embeddings": "gemini" if embeddings.available() else "off (keyword search)",
        "agent": {"name": agent.name, "connected": agent.connected},
        "notebooklm": get_notebooklm().status(),
        "lms": {"connector": "mock", "label": "Simulated university registration (demo)"},
    }


@router.get("/me")
def me():
    return get_student(current_student_id())


@router.get("/dashboard")
def dashboard():
    sid = current_student_id()
    student = get_student(sid)
    tz = student["timezone"]
    courses = fetch_all(
        """select course_id, course_code, course_title, credits, section, instructor, semester_name
           from v_student_courses
           where student_id = %s and is_current and enrollment_status = 'enrolled'
           order by course_code""",
        (sid,),
    )
    deadlines = fetch_all(
        """select assessment_id, type, title, due_at, weight_percent, course_id, course_code, source
           from v_student_deadlines where student_id = %s and due_at >= now()
           order by due_at limit 10""",
        (sid,),
    )
    today = fetch_all(
        """select i.id, i.title, i.starts_at, i.ends_at, i.priority, i.is_done, i.course_id
           from study_plan_items i join study_plans p on p.id = i.plan_id
           where p.student_id = %s and p.status = 'active'
             and (i.starts_at at time zone %s)::date = (now() at time zone %s)::date
           order by i.starts_at""",
        (sid, tz, tz),
    )
    progress = fetch_one(
        """select count(*)::int as total, count(*) filter (where i.is_done)::int as done
           from study_plan_items i join study_plans p on p.id = i.plan_id
           where p.student_id = %s and p.status = 'active'""",
        (sid,),
    )
    activity = fetch_all(
        """(select 'conversation' as kind, id, coalesce(title, kind::text) as title, updated_at as at
            from conversations where student_id = %s)
           union all
           (select 'document', id, title, created_at from documents where uploaded_by = %s)
           union all
           (select 'note', id, topic, created_at from notes where student_id = %s)
           order by at desc limit 6""",
        (sid, sid, sid),
    )
    return {
        "student": {"id": student["id"], "full_name": student["full_name"],
                    "program_name": student["program_name"], "semester": student["current_semester_name"],
                    "institution_name": student["institution_name"]},
        "courses": courses,
        "upcoming_deadlines": deadlines,
        "today_schedule": today,
        "study_progress": {**progress, "percent": round(100 * progress["done"] / progress["total"]) if progress["total"] else 0},
        "recent_activity": activity,
        "notebooklm": get_notebooklm().status(),
    }


@router.get("/courses")
def list_courses(include_past: bool = False):
    sid = current_student_id()
    return fetch_all(
        f"""select v.course_id, v.course_code, v.course_title, v.credits, v.section, v.instructor,
                   v.semester_name, v.is_current, v.enrollment_status, v.grade,
                   (select count(*)::int from documents d where d.course_id = v.course_id) as document_count,
                   (select count(*)::int from v_student_deadlines dl
                     where dl.student_id = v.student_id and dl.course_id = v.course_id and dl.due_at >= now()) as upcoming_deadlines
            from v_student_courses v
            where v.student_id = %s {'' if include_past else "and v.is_current"}
              and v.enrollment_status in ('enrolled', 'completed')
            order by v.is_current desc, v.course_code""",
        (sid,),
    )


@router.get("/courses/{course_id}")
def course_detail(course_id: UUID):
    sid = current_student_id()
    course = require_course_access(sid, course_id)
    course["deadlines"] = fetch_all(
        """select assessment_id, type, title, due_at, weight_percent, topics, instructions, source
           from v_student_deadlines where student_id = %s and course_id = %s order by due_at""",
        (sid, str(course_id)),
    )
    course["documents"] = fetch_all(
        """select id, title, file_type, status, page_count, created_at, notebooklm_status
           from documents where course_id = %s order by created_at desc""",
        (str(course_id),),
    )
    nb = fetch_one("select * from course_notebooks where course_id = %s", (str(course_id),))
    course["notebook"] = nb or {"status": "not_connected"}
    return course
