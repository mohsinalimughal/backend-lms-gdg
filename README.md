# CampusPilot backend (FastAPI + Supabase, deploys on Vercel)

Python FastAPI API for the CampusPilot MVP: 41 endpoints covering the dashboard, course files,
AI assistant, study planner, course enrollment, FAQ and NotebookLM. No login: every request acts
as the seeded demo student **Ayesha Khan**.

```
app/
  main.py            FastAPI app (Vercel finds `app` here automatically)
  config.py          settings from environment variables
  db.py              database helpers (psycopg 3, plain SQL)
  deps.py            current student + course access checks
  errors.py          one error shape: {"error": {"code", "message"}}
  schemas.py         Pydantic request models = the API contract
  routers/           dashboard, documents, chat, planner, enrollment, faqs, notebooklm
  services/          extraction (PDF/PPTX), embeddings, retrieval, planner engine, recommendations, storage
  adapters/          agents (agent team plugs in here), notebooklm (Enterprise API or off)
supabase/            database schema + demo data (run once in Supabase)
tests/               13 end-to-end tests against a real Postgres
AGENT_CONTRACT.md    what the agent team must provide
```

## 1. Set up Supabase (once)

1. Create a Supabase project.
2. **SQL Editor > New query**: paste all of `supabase/campuspilot_full_schema.sql`, click **Run**.
3. Check: `select count(*) from v_student_deadlines;` gives **5**.

## 2. Run locally

```bash
python -m venv .venv
source .venv/bin/activate          # Windows: .venv\Scripts\activate
pip install -r requirements.txt
cp .env.example .env               # then fill in the values (see below)
uvicorn app.main:app --reload
```
Open **http://127.0.0.1:8000/docs** to try every endpoint in the browser. Start with `GET /api/health`.

Values for `.env`, all from Supabase:
- `DATABASE_URL`: **Connect** (top bar) > **Transaction pooler** connection string (port 6543), with your database password.
- `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`: **Project Settings > API**. The service-role key is secret: backend only.
- `GEMINI_API_KEY` (optional): from Google AI Studio. Without it, search uses keywords instead of embeddings.

## 3. Deploy on Vercel

1. Push this repo to GitHub.
2. Vercel > **Add New > Project** > import the repo. Framework is detected as FastAPI (entrypoint `app/main.py`).
3. **Settings > Environment Variables**: add the same values as `.env`.
4. Deploy, then open `https://YOUR-APP.vercel.app/api/health`.
5. Give the frontend team the URL. They call it from the browser; set `CORS_ORIGINS` to their URL when it's final.

File uploads are limited to 4 MB by default (Vercel's standard request limit is 4.5 MB). Vercel has a
Public Beta for up to 20 MiB request bodies (env `VERCEL_SUPPORT_LARGE_REQUEST_BODY=1`); if you enable it,
raise `MAX_UPLOAD_MB`.

## 4. Run the tests

Needs a local Postgres 16 with pgvector.
```bash
pip install -r requirements-dev.txt
TEST_ADMIN_DSN=postgresql://postgres:YOURPASSWORD@localhost:5432/postgres pytest -q
```
Each run builds a fresh temporary database from `supabase/campuspilot_full_schema.sql` and drops it after.

## 5. Main flows for the frontend

| Screen | Calls |
|---|---|
| Dashboard | `GET /api/dashboard` |
| My Courses | `GET /api/courses`, `GET /api/courses/{id}` |
| Course Materials | `POST /api/documents` (form-data: `course_id`, `file`, optional `title`), `GET /api/documents?course_id=` |
| AI Assistant / Assignment Help | `POST /api/chat` `{message, kind, course_id?, assessment_id?, conversation_id?}` → `message.citations[]` |
| Notes | `POST /api/notes` `{course_id, topic}`, `GET /api/notes` |
| Study Planner | `PUT /api/availability`, `POST /api/study-plans`, `GET /api/study-plans/current`, `PATCH /api/study-plans/items/{id}`, `POST /api/study-plans/{id}/revise`, `GET/POST/PATCH/DELETE /api/deadlines` |
| Course Enrollment | `GET /api/catalog`, `POST /api/enrollment/recommendations`, `POST /api/enrollment/proposals`, then `/validate`, `/approve`, `/submit` (header `Idempotency-Key: <crypto.randomUUID()>`) |
| FAQ | `GET /api/faqs`, `POST /api/faqs/ask` `{question}` |
| Status badges | `GET /api/health`, `GET /api/notebooklm/status` |

Errors always look like `{"error": {"code": "not_found", "message": "Course not found"}}`.

## 6. What is real, mock or not connected

| Feature | State |
|---|---|
| Dashboard, deadlines, planner, enrollment rules | Real, on demo data |
| Course registration | **Mock** university system (`mock_lms` schema), labelled in every response |
| PDF/PPTX upload, text, page/slide citations | Real |
| AI answers and notes | **Stub** until the agent team sets `AGENT_MODULE` (see AGENT_CONTRACT.md) |
| Semantic search | Real when `GEMINI_API_KEY` is set, keyword search otherwise |
| NotebookLM sync + audio overview | Code follows Google's documented Enterprise API but is **untested**. Shows "not configured" until env vars are set, and "synced" only after NotebookLM accepts the files |

## 7. NotebookLM (optional)

Needs a Google Cloud project with a NotebookLM Enterprise subscription (14-day free trial), a licensed
user, and an OAuth client. Set `NOTEBOOKLM_PROJECT_NUMBER`, `NOTEBOOKLM_LOCATION`,
`NOTEBOOKLM_ENDPOINT_LOCATION`, `NOTEBOOKLM_OAUTH_CLIENT_ID`, `NOTEBOOKLM_OAUTH_CLIENT_SECRET` and
`NOTEBOOKLM_OAUTH_REFRESH_TOKEN` (the licensed user's). Then call `POST /api/courses/{id}/notebook/sync`.
NotebookLM's API has no question-answer method, so answers always come from the agent (Gemini).
Docs: https://docs.cloud.google.com/agentspace/notebooklm-enterprise/docs/api-notebooks
