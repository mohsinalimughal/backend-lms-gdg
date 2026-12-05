"""Who is the current student, and what may they see.

No login in the MVP: everyone is the demo student. When login is added later, only
current_student_id() changes (read the user from the Supabase JWT instead)."""
from uuid import UUID

from .config import settings
from .db import fetch_one
from .errors import ApiError, not_found


def current_student_id() -> str:
    return settings.demo_student_id


def get_student(student_id: str) -> dict:
    row = fetch_one(
        """select s.id, s.full_name, s.university_id, s.email,
                  i.id as institution_id, i.name as institution_name, i.timezone,
                  i.max_credits_per_semester,
                  p.id as program_id, p.code as program_code, p.name as program_name,
                  sem.id as current_semester_id, sem.name as current_semester_name
           from students s
           join institutions i on i.id = s.institution_id
           left join programs p on p.id = s.program_id
           left join semesters sem on sem.id = s.current_semester_id
           where s.id = %s""",
        (student_id,),
    )
    if not row:
        raise ApiError(500, "demo_student_missing",
                       "The demo student is not in the database. Run seed.sql in Supabase.")
    return row


def require_course_access(student_id: str, course_id: UUID | str, conn=None) -> dict:
    """DOC-05: a student only sees courses they are or were enrolled in."""
    row = fetch_one(
        """select c.id, c.code, c.title, c.credits, c.description, c.ai_use_policy
           from courses c
           where c.id = %s and exists (
             select 1 from enrollments e join offerings o on o.id = e.offering_id
             where e.student_id = %s and o.course_id = c.id
               and e.status in ('enrolled', 'completed'))""",
        (str(course_id), student_id),
        conn=conn,
    )
    if not row:
        raise not_found("Course")
    return row
