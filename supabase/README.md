# CampusPilot MVP: database schema (Supabase)

Backend owner: Asif. Share this file with the frontend and agent teams.

## 1. How it works (short version)

```
Frontend (Vercel)  --->  Backend API (FastAPI on Vercel)  --->  Supabase (Postgres + Storage)
                                   |
                                   +--->  Agent code (Gemini) uses the same backend functions
```

* **No login for the MVP.** There is one demo student, *Ayesha Khan*, with id
  `00000000-0000-0000-0000-000000000001`. The frontend sends this id to the backend.
* **Only the backend talks to Supabase**, using the `service_role` key (kept in Vercel
  environment variables, never in frontend code). Row Level Security is on with no
  policies, so the public `anon` key can read nothing. The frontend must not use
  supabase-js for data.
* **The LMS is a mock.** Course catalog data is in normal tables, and the "registration
  system" is the `mock_lms` schema. That matches PRD section 5 (a clearly labelled mock connector).

## 2. Set it up in Supabase (about 5 minutes)

**Quickest way:** paste `campuspilot_full_schema.sql` (all files below in one) into the SQL Editor and click Run once, on an empty project. Or run the files one by one:

1. Open your Supabase project, then **SQL Editor > New query**.
2. Paste and run each file **in this order**:
   1. `migrations/0001_schema.sql` (tables)
   2. `migrations/0002_functions.sql` (rules, mock LMS, search, views)
   3. `migrations/0003_storage.sql` (private bucket `course-documents`)
   4. `migrations/0004_notebooklm_faq.sql` (NotebookLM references, university FAQs)
   5. `seed.sql` (demo data; you can re-run it any time to reset the demo)
3. Test: run `select * from v_student_deadlines;` and you should see 5 deadlines.

All files were tested on PostgreSQL 16 with pgvector before sharing.

## 3. Tables

| Area | Table | What it holds |
|---|---|---|
| Catalog | `institutions`, `programs`, `semesters` | One fictional university, BSCS, 3 semesters |
| | `courses`, `course_prerequisites` | Courses and "needs X first" rules |
| | `offerings`, `offering_meetings` | A course section in a semester, seats, weekly class times |
| Student | `students` | The demo student |
| | `enrollments` | Past courses (with grade) and current courses |
| Deadlines | `assessments` | Quizzes, assignments, midterms; `student_id` set = manually added deadline |
| Documents | `documents` | Uploaded PDF/PPTX (file is in Storage bucket `course-documents`) |
| | `document_chunks` | Extracted text with page/slide number and a 768-dim embedding |
| AI chat | `conversations`, `messages` | Chat history; `messages.citations` holds the sources |
| | `notes` | Saved topic notes |
| Planner | `study_availability` | Weekly free time |
| | `study_plans`, `study_plan_items` | A plan and its study blocks; a revision is a new plan with `parent_plan_id` |
| Enrollment | `enrollment_proposals`, `enrollment_proposal_items` | The course list the agent proposes |
| | `enrollment_approvals` | Student's approval, tied to the exact course list |
| | `enrollment_requests` | One submission to the LMS (protected against double clicks) |
| Audit | `action_logs` | Append-only history of every enrollment step |
| NotebookLM | `course_notebooks`, `documents.notebooklm_*` | Notebook link and status per course; filled only from real API replies |
| FAQ | `faqs` | University answers the assistant may use (5 demo rows) |

Ready-made views for screens: `v_student_courses`, `v_student_deadlines`, `v_course_catalog`.

```mermaid
erDiagram
  institutions ||--o{ programs : has
  institutions ||--o{ semesters : has
  institutions ||--o{ courses : has
  courses ||--o{ course_prerequisites : needs
  courses ||--o{ offerings : "taught as"
  semesters ||--o{ offerings : in
  offerings ||--o{ offering_meetings : meets
  students ||--o{ enrollments : takes
  offerings ||--o{ enrollments : has
  offerings ||--o{ assessments : has
  courses ||--o{ documents : has
  documents ||--o{ document_chunks : "split into"
  students ||--o{ conversations : has
  conversations ||--o{ messages : has
  students ||--o{ study_plans : has
  study_plans ||--o{ study_plan_items : has
  students ||--o{ enrollment_proposals : has
  enrollment_proposals ||--o{ enrollment_proposal_items : lists
  enrollment_proposals ||--o{ enrollment_approvals : "approved by"
  enrollment_approvals ||--|| enrollment_requests : "submitted as"
```

## 4. Demo data (fixed ids you can hardcode)

| Thing | Id |
|---|---|
| Student Ayesha Khan | `00000000-0000-0000-0000-000000000001` |
| Fall 2026 (current) | `00000000-0000-0000-0000-0000000000f1` |
| Spring 2027 (next, enrollment open) | `00000000-0000-0000-0000-0000000000f2` |
| CS201 Data Structures (current) | `00000000-0000-0000-0000-0000000000c1` |
| CS210 Database Systems (current) | `00000000-0000-0000-0000-0000000000c2` |

* **Passed before:** CS101 (B+), MTH101 (A-).
* **Deadlines (relative to when the seed runs):** CS201 Quiz 1 (+3 days), CS210 Quiz 2 (+4),
  CS201 Assignment 2 BST (+6), CS210 Quiz 3 (+10), CS201 Midterm (+14).
* **Free time:** Mon to Fri 7 to 9 PM, Saturday 10 AM to 1 PM.
* **Spring 2027 sections, one per PRD test case:**

| Course | Result when proposed | Why |
|---|---|---|
| CS220 OOP | Eligible | Needs CS101, passed |
| MTH201 Linear Algebra | Eligible | Needs MTH101, passed |
| CS230 Web Development | Blocked | Section is full |
| CS240 Software Engineering | Blocked if taken with CS220 | Timetable clash (Mon/Wed) |
| CS301 Algorithms | Not eligible | Needs CS201, still in progress |

## 5. Enrollment flow (how approval is enforced)

```
draft --validate--> validated --approve--> approved --submit--> completed / partially_completed / rejected
  ^                                                   |
  +---- any change to the course list resets to draft (old approval stops counting)
```

The backend calls these database functions (`supabase.rpc(name, params)`):

| Step | Function | Returns |
|---|---|---|
| Is a course allowed? | `check_course_eligibility(p_student_id, p_course_id)` | `eligible`, `missing_prerequisites` |
| Check a proposal | `validate_enrollment_proposal(p_proposal_id)` | `ok`, per-course `problems`, `total_credits` |
| Student approves | `approve_enrollment_proposal(p_proposal_id, p_student_id)` | `ok`, `approval_id` |
| Submit to mock LMS | `submit_enrollment_proposal(p_proposal_id, p_student_id, p_idempotency_key)` | `status` (confirmed / partially_completed / rejected / blocked), per-course `results` with `transaction_id` and `verified` |

Rules the database enforces, so nobody can skip them from the API or the agent:
* No approval means no submission (`status: "blocked"`).
* Changing the list after approving needs a fresh validate and approve.
* Seats are re-checked under a lock at submit time, so a section that filled up meanwhile comes back `rejected`.
* Sending the same `idempotency_key` twice returns the first result and takes no extra seat.
* A proposal that was submitted cannot be edited, and `action_logs` cannot be edited or deleted.

## 6. Suggested API for the frontend (draft, we can change it)

All under `/api`, with `student_id` fixed to the demo student for the MVP.

| Screen | Method and path | Reads / writes |
|---|---|---|
| Dashboard | `GET /api/dashboard` | `v_student_courses` (current), `v_student_deadlines` (upcoming) |
| Courses | `GET /api/courses/{course_id}` | course, deadlines, documents |
| Upload | `POST /api/documents` (multipart: file, course_id) | Storage + `documents` (status `processing` until the agent finishes) |
| Documents | `GET /api/documents?course_id=` | `documents` |
| Chat / notes / assignment help | `POST /api/chat` `{conversation_id?, kind, course_id?, assessment_id?, message}` | `conversations`, `messages` (answer includes `citations`) |
| Notes | `GET /api/notes`, `POST /api/notes` | `notes` |
| Deadlines | `POST /api/deadlines` (manual) | `assessments` with `student_id` |
| Availability | `GET/PUT /api/availability` | `study_availability` |
| Study plan | `POST /api/study-plans` (generate), `GET /api/study-plans/latest`, `POST /api/study-plans/{id}/revise` | `study_plans`, `study_plan_items` |
| Catalog | `GET /api/catalog?semester_id=` | `v_course_catalog` + eligibility per course |
| Enrollment | `POST /api/enrollment/proposals`, `POST .../{id}/validate`, `POST .../{id}/approve`, `POST .../{id}/submit` | functions in section 5 |

## 7. Notes for the agent team

* **Embeddings:** `document_chunks.embedding` is `vector(768)`. With Gemini embeddings, request
  `output_dimensionality = 768`. Tell Asif if you use a different size; it is a one-line change.
* **Search:** `match_document_chunks(query_embedding, p_course_id, match_count)` for vector search, and
  `search_document_chunks_text(p_course_id, p_query, match_count)` as a keyword fallback.
  Both return `document_title`, `page_number` / `slide_number` for citations.
* **Assignment help:** `courses.ai_use_policy` holds each course's AI rule (PRD AST-05).
* **Planner:** mark AI estimates with `study_plan_items.is_estimate = true` (PRD PLN-05).
* The agent should never write to `enrollments` directly. It creates a proposal and the backend runs the functions above.
