"""End-to-end API tests against the real schema (one demo student).
Run:  pip install -r requirements-dev.txt  then  pytest -q"""
from datetime import datetime, timedelta, timezone
import uuid

from tests.conftest import make_pdf, make_pptx


def test_health_and_profile(client):
    h = client.get("/api/health").json()
    assert h["database"] == "ok"
    assert h["notebooklm"]["status"] == "not_configured"
    assert h["agent"]["connected"] is False
    me = client.get("/api/me").json()
    assert me["full_name"] == "Ayesha Khan"


def test_dashboard(client):
    d = client.get("/api/dashboard").json()
    assert {c["course_code"] for c in d["courses"]} == {"CS201", "CS210"}
    assert len(d["upcoming_deadlines"]) == 5
    assert d["upcoming_deadlines"][0]["title"].startswith("Quiz 1")


def test_course_access(client, ids):
    assert client.get(f"/api/courses/{ids['cs201']}").json()["code"] == "CS201"
    r = client.get(f"/api/courses/{ids['cs301']}")  # never enrolled -> hidden
    assert r.status_code == 404 and r.json()["error"]["code"] == "not_found"


def test_validation_error_shape(client):
    r = client.post("/api/chat", json={"message": ""})
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "invalid_input"


def test_upload_rejects_bad_files(client, ids):
    r = client.post("/api/documents", data={"course_id": ids["cs201"]},
                    files={"file": ("notes.txt", b"hello", "text/plain")})
    assert r.status_code == 415
    r = client.post("/api/documents", data={"course_id": ids["cs201"]},
                    files={"file": ("fake.pdf", b"not a pdf", "application/pdf")})
    assert r.status_code == 415 and r.json()["error"]["code"] == "invalid_file"


def test_upload_pdf_and_pptx_then_ask(client, ids):
    pdf = make_pdf(["Lecture 6 Trees.", "A binary search tree keeps smaller keys in the left subtree and larger keys in the right subtree.",
                    "Hash tables map keys to buckets using a hash function."])
    r = client.post("/api/documents", data={"course_id": ids["cs201"], "title": "Lecture 6 Trees"},
                    files={"file": ("lecture6.pdf", pdf, "application/pdf")})
    assert r.status_code == 201, r.text
    doc = r.json()
    assert doc["status"] == "ready" and doc["page_count"] == 3 and doc["chunks"] >= 3

    pptx = make_pptx([("Normalization", "First normal form removes repeating groups."),
                      ("Functional dependencies", "A determines B when each A value maps to one B value.")])
    r = client.post("/api/documents", data={"course_id": ids["cs210"]},
                    files={"file": ("week5.pptx", pptx, "application/vnd.openxmlformats-officedocument.presentationml.presentation")})
    assert r.status_code == 201, r.text
    assert r.json()["status"] == "ready"

    # grounded answer with a real page citation (stub agent)
    r = client.post("/api/chat", json={"message": "How does a binary search tree store smaller keys?",
                                       "course_id": ids["cs201"]})
    body = r.json()
    assert r.status_code == 200, r.text
    assert body["grounded"] is True
    assert body["message"]["citations"][0]["page_number"] == 2
    conv = client.get(f"/api/conversations/{body['conversation_id']}").json()
    assert [m["role"] for m in conv["messages"]] == ["user", "assistant"]

    # slide citations for PPTX
    r = client.post("/api/chat", json={"message": "What is first normal form?", "course_id": ids["cs210"]})
    assert r.json()["message"]["citations"][0]["slide_number"] == 1

    # notes: found and not found
    r = client.post("/api/notes", json={"course_id": ids["cs201"], "topic": "binary search tree"})
    assert r.status_code == 201 and r.json()["saved"] is True
    r = client.post("/api/notes", json={"course_id": ids["cs201"], "topic": "quantum entanglement"})
    assert r.json()["found"] is False

    docs = client.get("/api/documents", params={"course_id": ids["cs201"]}).json()
    assert docs[0]["chunk_count"] >= 3


def test_assignment_help_uses_assignment(client, ids):
    dl = client.get("/api/deadlines").json()
    bst = next(d for d in dl if d["title"].startswith("Assignment 2"))
    r = client.post("/api/chat", json={"message": "I am stuck on the insert function",
                                       "kind": "assignment_help", "assessment_id": str(bst["assessment_id"])})
    assert r.status_code == 200, r.text
    assert "not connected" in r.json()["message"]["content"]


def test_faq(client):
    r = client.post("/api/faqs/ask", json={"question": "How many credits can I take in a semester?"}).json()
    assert r["found"] is True and "18" in r["answer"]
    r = client.post("/api/faqs/ask", json={"question": "Where is the swimming pool?"}).json()
    assert r["found"] is False


def test_manual_deadlines(client, ids):
    due = (datetime.now(timezone.utc) + timedelta(days=5)).isoformat()
    r = client.post("/api/deadlines", json={"title": "Group project draft", "type": "project",
                                            "due_at": due, "course_id": ids["cs210"]})
    assert r.status_code == 201, r.text
    did = r.json()["id"]
    assert client.patch(f"/api/deadlines/{did}", json={"title": "Project draft v2"}).json()["title"] == "Project draft v2"
    assert client.delete(f"/api/deadlines/{did}").status_code == 204
    lms = client.get("/api/deadlines").json()[0]
    r = client.patch(f"/api/deadlines/{lms['assessment_id']}", json={"title": "hack"})
    assert r.status_code == 403


def test_study_plan(client):
    slots = [{"day_of_week": d, "start_time": "19:00", "end_time": "21:00"} for d in range(1, 6)]
    slots.append({"day_of_week": 6, "start_time": "10:00", "end_time": "13:00"})
    slots.append({"day_of_week": 0, "start_time": "10:00", "end_time": "13:00"})
    assert len(client.put("/api/availability", json={"slots": slots}).json()) == 7
    r = client.put("/api/availability", json={"slots": [{"day_of_week": 1, "start_time": "10:00", "end_time": "09:00"}]})
    assert r.status_code == 422

    r = client.post("/api/study-plans", json={})
    assert r.status_code == 201, r.text
    plan = r.json()
    assert plan["items"], plan["warnings"]
    deadlines = {str(d["assessment_id"]): d for d in client.get("/api/deadlines").json()}
    for item in plan["items"]:
        due = datetime.fromisoformat(deadlines[str(item["assessment_id"])]["due_at"])
        assert datetime.fromisoformat(item["ends_at"]) <= due  # always before its due date
        assert item["is_estimate"] is True

    first = plan["items"][0]
    done = client.patch(f"/api/study-plans/items/{first['id']}", json={"is_done": True}).json()
    assert done["is_done"] is True
    rev = client.post(f"/api/study-plans/{plan['id']}/revise", json={}).json()
    assert rev["version"] == 2 and rev["parent_plan_id"] == plan["id"]
    assert client.get("/api/study-plans/current").json()["id"] == rev["id"]
    assert "progress" not in rev  # sanity: plan object, not dashboard
    assert client.get("/api/dashboard").json()["study_progress"]["total"] == len(rev["items"])


def test_recommendations(client, ids):
    r = client.post("/api/enrollment/recommendations", json={"interests": ["programming"]}).json()
    codes = [c["course_code"] for c in r["recommended"]]
    assert "CS301" not in codes and "CS230" not in codes          # ineligible / full
    assert not {"CS220", "CS240"} <= set(codes)                     # clash never both
    reasons = {c["course_code"]: c["reason"] for c in r["not_recommended"]}
    assert "CS201" in reasons["CS301"] and "full" in reasons["CS230"]


def test_enrollment_flow(client, ids):
    # clash -> invalid -> cannot approve
    r = client.post("/api/enrollment/proposals", json={"semester_id": ids["spring27"], "items": [
        {"offering_id": ids["cs220_a"]}, {"offering_id": ids["cs240_clash"]}]})
    assert r.status_code == 201
    p = r.json()
    assert p["status"] == "draft" and p["can_approve"] is False
    assert client.post(f"/api/enrollment/proposals/{p['id']}/approve").status_code == 409

    # fix the list -> validated -> approve
    p = client.put(f"/api/enrollment/proposals/{p['id']}/items", json={"items": [
        {"offering_id": ids["cs220_a"]}, {"offering_id": ids["mth201_a"]}]}).json()
    assert p["status"] == "draft"
    v = client.post(f"/api/enrollment/proposals/{p['id']}/validate").json()
    assert v["validation"]["ok"] is True and v["proposal"]["status"] == "validated"
    assert client.post(f"/api/enrollment/proposals/{p['id']}/approve").json()["proposal"]["status"] == "approved"

    # submit needs a key; same key twice = one enrollment
    assert client.post(f"/api/enrollment/proposals/{p['id']}/submit").status_code == 400
    key = str(uuid.uuid4())
    r = client.post(f"/api/enrollment/proposals/{p['id']}/submit", headers={"Idempotency-Key": key}).json()
    assert r["result"]["status"] == "confirmed" and r["result"]["confirmed_count"] == 2
    assert all(x["verified"] for x in r["result"]["results"])
    again = client.post(f"/api/enrollment/proposals/{p['id']}/submit", headers={"Idempotency-Key": key}).json()
    assert again["result"]["duplicate"] is True

    # submitted proposal is locked
    r = client.put(f"/api/enrollment/proposals/{p['id']}/items", json={"items": [{"offering_id": ids["cs240_clash"]}]})
    assert r.status_code == 409

    # approval needed before submit
    p2 = client.post("/api/enrollment/proposals", json={"semester_id": ids["spring27"], "items": [
        {"offering_id": ids["cs240_clash"]}]}).json()
    r = client.post(f"/api/enrollment/proposals/{p2['id']}/submit", headers={"Idempotency-Key": str(uuid.uuid4())})
    assert r.status_code == 409 and r.json()["error"]["code"] == "approval_required"


def test_notebooklm_not_configured(client, ids):
    assert client.get("/api/notebooklm/status").json()["status"] == "not_configured"
    r = client.post(f"/api/courses/{ids['cs201']}/notebook/sync").json()
    assert r["status"] == "not_connected"
