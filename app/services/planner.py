"""Deterministic study-plan engine (no AI): same inputs -> same plan.

Rules:
1. Each deadline needs an estimated number of study minutes (by type; labelled as an estimate).
2. Free time comes from the student's weekly availability.
3. Free time is cut into blocks; each block goes to the task with the EARLIEST due date
   that still needs time and is due after that block ends.
4. Time that does not fit before a due date is reported as a warning, never hidden.
"""
from dataclasses import dataclass, field
from datetime import date, datetime, time, timedelta
from zoneinfo import ZoneInfo

EFFORT_MINUTES = {"quiz": 120, "assignment": 240, "midterm": 480, "final": 600, "project": 360, "other": 120}
VERB = {"quiz": "Prepare for", "assignment": "Work on", "midterm": "Revise for",
        "final": "Revise for", "project": "Work on", "other": "Work on"}
MAX_DAYS = 30


@dataclass
class Task:
    assessment_id: str
    course_id: str | None
    course_code: str | None
    type: str
    title: str
    due_at: datetime
    weight: float | None
    needed: int
    remaining: int = field(init=False)

    def __post_init__(self):
        self.remaining = self.needed


def _priority(task: Task, now: datetime) -> int:
    """1 = highest. Sooner and heavier tasks come first."""
    days = max((task.due_at - now).total_seconds() / 86400, 0.25)
    score = (task.weight or 5) / days
    if score >= 5:
        return 1
    if score >= 2:
        return 2
    if score >= 1:
        return 3
    if score >= 0.4:
        return 4
    return 5


def _day_of_week(d: date) -> int:
    return (d.weekday() + 1) % 7  # Python: Monday=0 -> schema: Sunday=0


def build_plan(
    deadlines: list[dict],
    availability: list[dict],
    tz_name: str,
    now: datetime,
    starts_on: date | None = None,
    ends_on: date | None = None,
    block_minutes: int = 60,
    done_minutes: dict[str, int] | None = None,
) -> dict:
    tz = ZoneInfo(tz_name)
    now = now.astimezone(tz)
    start_day = starts_on or now.date()
    done_minutes = done_minutes or {}

    tasks = []
    for d in deadlines:
        due = d["due_at"].astimezone(tz)
        if due <= now:
            continue
        need = EFFORT_MINUTES.get(d["type"], 120) - done_minutes.get(str(d["assessment_id"]), 0)
        if need <= 0:
            continue
        tasks.append(Task(str(d["assessment_id"]), str(d["course_id"]) if d.get("course_id") else None,
                          d.get("course_code"), d["type"], d["title"], due,
                          float(d["weight_percent"]) if d.get("weight_percent") is not None else None, need))
    tasks.sort(key=lambda t: t.due_at)

    last_due = max((t.due_at.date() for t in tasks), default=start_day)
    end_day = min(ends_on or last_due, start_day + timedelta(days=MAX_DAYS))

    # free blocks, in time order
    blocks: list[tuple[datetime, datetime]] = []
    day = start_day
    while day <= end_day:
        for slot in sorted((s for s in availability if s["day_of_week"] == _day_of_week(day)),
                           key=lambda s: s["start_time"]):
            s_start = datetime.combine(day, slot["start_time"], tz)
            s_end = datetime.combine(day, slot["end_time"], tz)
            if s_end <= now:
                continue
            if s_start < now:  # start at the next half hour
                mins = (now.minute // 30 + 1) * 30
                s_start = now.replace(minute=0, second=0, microsecond=0) + timedelta(minutes=mins)
            cur = s_start
            while cur < s_end:
                nxt = min(cur + timedelta(minutes=block_minutes), s_end)
                if (nxt - cur) >= timedelta(minutes=30):
                    blocks.append((cur, nxt))
                cur = nxt
        day += timedelta(days=1)

    items = []
    for b_start, b_end in blocks:
        task = next((t for t in tasks if t.remaining > 0 and t.due_at >= b_end), None)
        if task is None:
            continue
        minutes = min(int((b_end - b_start).total_seconds() // 60), task.remaining)
        task.remaining -= minutes
        due_txt = task.due_at.strftime("%a %d %b, %I:%M %p")
        weight_txt = f", worth {task.weight:g}%" if task.weight is not None else ""
        items.append({
            "assessment_id": task.assessment_id,
            "course_id": task.course_id,
            "title": f"{VERB.get(task.type, 'Work on')} {task.title}" + (f" ({task.course_code})" if task.course_code else ""),
            "starts_at": b_start,
            "ends_at": b_start + timedelta(minutes=minutes),
            "estimated_minutes": minutes,
            "priority": _priority(task, now),
            "reason": f"{task.type.capitalize()} due {due_txt}{weight_txt}. Earliest deadline is scheduled first.",
            "is_estimate": True,
        })

    warnings = [
        f"Not enough free time before {t.title} (due {t.due_at.strftime('%a %d %b')}): "
        f"about {t.remaining} minutes could not be scheduled. Add study hours or start earlier."
        for t in tasks if t.remaining > 0
    ]
    if not availability:
        warnings.insert(0, "No study availability is set. Add your free hours first.")

    return {
        "starts_on": start_day,
        "ends_on": max(end_day, start_day),
        "items": items,
        "warnings": warnings,
        "effort_note": "Study times are estimates (quiz 2h, assignment 4h, project 6h, midterm 8h, final 10h), not facts.",
        "tasks": [{"assessment_id": t.assessment_id, "title": t.title, "estimated_minutes": t.needed,
                   "unscheduled_minutes": t.remaining, "priority": _priority(t, now)} for t in tasks],
    }
