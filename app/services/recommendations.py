"""Course recommendations (ENR-03): rule-based, so it never invents a prerequisite.

Input: the semester catalog with eligibility already checked by the database.
Output: a clash-free, within-credit-limit selection + a reason for every course
(including why the others were left out)."""


def _overlaps(a: list[dict], b: list[dict]) -> bool:
    for m1 in a:
        for m2 in b:
            if m1["day_of_week"] == m2["day_of_week"] and m1["start_time"] < m2["end_time"] and m2["start_time"] < m1["end_time"]:
                return True
    return False


def _norm_meetings(meetings: list[dict]) -> list[dict]:
    # times arrive from JSON as "HH:MM:SS" strings; string comparison works for that format
    return [{"day_of_week": m["day_of_week"], "start_time": str(m["start_time"]), "end_time": str(m["end_time"])}
            for m in meetings]


def recommend(catalog: list[dict], interests: list[str], max_credits: int) -> dict:
    words = [w.lower().strip() for w in interests if w.strip()]
    candidates, excluded = [], []

    for row in catalog:
        elig = row["eligibility"]
        base = {"offering_id": row["offering_id"], "course_id": row["course_id"], "course_code": row["course_code"],
                "course_title": row["course_title"], "credits": row["credits"], "section": row["section"],
                "seats_left": row["seats_left"], "prerequisites": row["prerequisites"]}
        if elig["already_passed"]:
            excluded.append({**base, "reason": "Already passed."})
        elif elig["missing_prerequisites"]:
            excluded.append({**base, "reason": "Not eligible: missing " + ", ".join(elig["missing_prerequisites"]) + "."})
        elif row["status"] != "open":
            excluded.append({**base, "reason": f"Section is {row['status']}."})
        elif row["seats_left"] <= 0:
            excluded.append({**base, "reason": "Section is full."})
        else:
            text = f"{row['course_title']} {row.get('description') or ''}".lower()
            matched = [w for w in words if w in text]
            candidates.append({**base, "_meet": _norm_meetings(row["meetings"]), "_score": len(matched), "_matched": matched})

    # interest matches first, then more seats left, then course code (stable, predictable)
    candidates.sort(key=lambda c: (-c["_score"], -c["seats_left"], c["course_code"]))

    chosen, credits = [], 0
    for c in candidates:
        if any(c["course_id"] == x["course_id"] for x in chosen):
            continue
        clash = next((x for x in chosen if _overlaps(c["_meet"], x["_meet"])), None)
        if clash:
            excluded.append({**_public(c), "reason": f"Timetable clash with {clash['course_code']}."})
            continue
        if credits + c["credits"] > max_credits:
            excluded.append({**_public(c), "reason": f"Would exceed the {max_credits}-credit limit."})
            continue
        reason = "Eligible: prerequisites met"
        if c["prerequisites"]:
            reason += f" ({', '.join(c['prerequisites'])} passed)"
        if c["_matched"]:
            reason += f"; matches your interest in {', '.join(c['_matched'])}"
        reason += f"; {c['seats_left']} seats left."
        chosen.append({**c, "reason": reason})
        credits += c["credits"]

    return {"recommended": [_public(c) | {"reason": c["reason"]} for c in chosen],
            "total_credits": credits, "max_credits": max_credits, "not_recommended": excluded}


def _public(c: dict) -> dict:
    return {k: v for k, v in c.items() if not k.startswith("_") and k != "reason"}
