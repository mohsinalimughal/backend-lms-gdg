-- =====================================================================
-- CampusPilot MVP - database schema (Supabase / PostgreSQL)
-- File 1 of 4: tables, enums, indexes
--
-- MVP decisions:
--   * No login page. One demo student is seeded (fixed id below).
--     The frontend sends that student_id to the backend.
--   * Only the backend (FastAPI on Vercel, using the Supabase service-role
--     key) talks to the database. The frontend never uses the database
--     directly. RLS is switched on with no policies so the public anon key
--     can read nothing.
--   * The "LMS" is simulated: catalog data lives in these tables and the
--     mock connector lives in the schema mock_lms (file 0002).
-- Demo student id: 00000000-0000-0000-0000-000000000001
-- =====================================================================

-- Supabase keeps extensions in the "extensions" schema (already on its search_path)
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create extension if not exists vector with schema extensions;

-- ---------- Enums ----------------------------------------------------
create type enrollment_status   as enum ('enrolled', 'completed', 'dropped', 'pending', 'rejected');
create type offering_status     as enum ('open', 'closed', 'cancelled');
create type assessment_type     as enum ('assignment', 'quiz', 'midterm', 'final', 'project', 'other');
create type record_source       as enum ('lms', 'manual');
create type document_file_type  as enum ('pdf', 'pptx');
create type document_status     as enum ('uploaded', 'processing', 'ready', 'failed');
create type conversation_kind   as enum ('general', 'assignment_help', 'notes', 'study_plan', 'enrollment');
create type message_role        as enum ('user', 'assistant', 'tool', 'system');
create type study_plan_status   as enum ('active', 'archived');
create type proposal_status     as enum ('draft', 'validated', 'approved', 'submitted',
                                         'completed', 'partially_completed', 'rejected', 'failed', 'cancelled');
create type request_status      as enum ('pending', 'confirmed', 'partially_completed', 'rejected', 'failed');
create type item_result         as enum ('pending', 'confirmed', 'rejected');
create type actor_type          as enum ('student', 'agent', 'system');

-- ---------- Institution and catalog ---------------------------------
create table institutions (
  id                      uuid primary key default gen_random_uuid(),
  name                    text not null,
  timezone                text not null default 'Asia/Karachi',
  lms_provider            text not null default 'mock',          -- mock | moodle | canvas | ...
  max_credits_per_semester int  not null default 18,
  passing_grades          text[] not null default array['A','A-','B+','B','B-','C+','C','C-','D+','D'],
  created_at              timestamptz not null default now()
);

create table programs (
  id              uuid primary key default gen_random_uuid(),
  institution_id  uuid not null references institutions(id) on delete cascade,
  code            text not null,
  name            text not null,
  required_credits int not null default 130,
  unique (institution_id, code)
);

create table semesters (
  id                     uuid primary key default gen_random_uuid(),
  institution_id         uuid not null references institutions(id) on delete cascade,
  code                   text not null,                 -- e.g. FA26, SP27
  name                   text not null,                 -- e.g. Fall 2026
  starts_on              date not null,
  ends_on                date not null,
  enrollment_opens_at    timestamptz,
  enrollment_closes_at   timestamptz,
  is_current             boolean not null default false,
  unique (institution_id, code)
);

create table courses (
  id              uuid primary key default gen_random_uuid(),
  institution_id  uuid not null references institutions(id) on delete cascade,
  code            text not null,                         -- e.g. CS201
  title           text not null,
  credits         int  not null check (credits > 0),
  description     text,
  ai_use_policy   text,                                  -- AST-05: course rule for AI help
  unique (institution_id, code)
);

create table course_prerequisites (
  course_id              uuid not null references courses(id) on delete cascade,
  prerequisite_course_id uuid not null references courses(id) on delete cascade,
  primary key (course_id, prerequisite_course_id),
  check (course_id <> prerequisite_course_id)
);

-- A course taught in a semester (one row per section)
create table offerings (
  id            uuid primary key default gen_random_uuid(),
  course_id     uuid not null references courses(id) on delete cascade,
  semester_id   uuid not null references semesters(id) on delete cascade,
  section       text not null default 'A',
  instructor    text,
  capacity      int  not null check (capacity >= 0),
  seats_taken   int  not null default 0 check (seats_taken >= 0),
  status        offering_status not null default 'open',
  external_id   text,                                   -- id in the real LMS later
  unique (course_id, semester_id, section)
);

-- Weekly class times, used for timetable-conflict checks
create table offering_meetings (
  id           uuid primary key default gen_random_uuid(),
  offering_id  uuid not null references offerings(id) on delete cascade,
  day_of_week  smallint not null check (day_of_week between 0 and 6),  -- 0 = Sunday
  start_time   time not null,
  end_time     time not null,
  room         text,
  check (end_time > start_time)
);

-- ---------- Student ---------------------------------------------------
create table students (
  id                   uuid primary key default gen_random_uuid(),
  institution_id       uuid not null references institutions(id) on delete cascade,
  program_id           uuid references programs(id),
  full_name            text not null,
  university_id        text,
  email                text,
  current_semester_id  uuid references semesters(id),
  created_at           timestamptz not null default now()
);

-- Current AND past enrollments. Past ones have status 'completed' and a grade;
-- these are used for prerequisite checks.
create table enrollments (
  id                     uuid primary key default gen_random_uuid(),
  student_id             uuid not null references students(id) on delete cascade,
  offering_id            uuid not null references offerings(id) on delete cascade,
  status                 enrollment_status not null default 'enrolled',
  grade                  text,
  source                 record_source not null default 'lms',
  source_transaction_id  text,
  enrolled_at            timestamptz not null default now(),
  unique (student_id, offering_id)
);

-- ---------- Deadlines -------------------------------------------------
-- Quizzes, assignments, midterms, finals. LMS ones belong to an offering.
-- Manual ones (PLN-01) belong to one student.
create table assessments (
  id             uuid primary key default gen_random_uuid(),
  offering_id    uuid references offerings(id) on delete cascade,
  student_id     uuid references students(id) on delete cascade,
  type           assessment_type not null,
  title          text not null,
  instructions   text,
  topics         text[] not null default '{}',
  due_at         timestamptz not null,
  weight_percent numeric(5,2),
  source         record_source not null default 'lms',
  source_url     text,
  created_at     timestamptz not null default now(),
  check (offering_id is not null or student_id is not null)
);

-- ---------- Course documents (PDF / PPTX) -----------------------------
create table documents (
  id              uuid primary key default gen_random_uuid(),
  course_id       uuid not null references courses(id) on delete cascade,
  uploaded_by     uuid references students(id) on delete set null,
  title           text not null,
  file_type       document_file_type not null,
  storage_path    text not null unique,         -- path in bucket "course-documents"
  size_bytes      bigint,
  page_count      int,
  status          document_status not null default 'uploaded',
  error_message   text,
  created_at      timestamptz not null default now(),
  processed_at    timestamptz
);

-- Extracted text pieces + embeddings for search (DOC-02, DOC-04).
-- 768 dims = Gemini embeddings with output_dimensionality=768.
create table document_chunks (
  id            uuid primary key default gen_random_uuid(),
  document_id   uuid not null references documents(id) on delete cascade,
  course_id     uuid not null references courses(id) on delete cascade,
  chunk_index   int  not null,
  page_number   int,                           -- PDF page
  slide_number  int,                           -- PPTX slide
  heading       text,
  content       text not null,
  embedding     vector(768),
  content_tsv   tsvector generated always as (to_tsvector('english', content)) stored,
  unique (document_id, chunk_index)
);

-- ---------- AI chat ---------------------------------------------------
create table conversations (
  id             uuid primary key default gen_random_uuid(),
  student_id     uuid not null references students(id) on delete cascade,
  kind           conversation_kind not null default 'general',
  course_id      uuid references courses(id) on delete set null,
  assessment_id  uuid references assessments(id) on delete set null,
  title          text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table messages (
  id               uuid primary key default gen_random_uuid(),
  conversation_id  uuid not null references conversations(id) on delete cascade,
  role             message_role not null,
  content          text not null,
  -- [{ "document_id": "...", "title": "...", "page": 4, "slide": null, "chunk_id": "..." }]
  citations        jsonb not null default '[]',
  tool_calls       jsonb,
  created_at       timestamptz not null default now()
);

-- Saved topic notes (DOC-03)
create table notes (
  id           uuid primary key default gen_random_uuid(),
  student_id   uuid not null references students(id) on delete cascade,
  course_id    uuid references courses(id) on delete set null,
  topic        text not null,
  content_md   text not null,
  citations    jsonb not null default '[]',
  created_at   timestamptz not null default now()
);

-- ---------- Study planning --------------------------------------------
create table study_availability (
  id           uuid primary key default gen_random_uuid(),
  student_id   uuid not null references students(id) on delete cascade,
  day_of_week  smallint not null check (day_of_week between 0 and 6),
  start_time   time not null,
  end_time     time not null,
  check (end_time > start_time)
);

-- Each revision is a new row; parent_plan_id points to the previous version (PLN-04)
create table study_plans (
  id              uuid primary key default gen_random_uuid(),
  student_id      uuid not null references students(id) on delete cascade,
  title           text not null,
  starts_on       date not null,
  ends_on         date not null,
  status          study_plan_status not null default 'active',
  version         int  not null default 1,
  parent_plan_id  uuid references study_plans(id) on delete set null,
  request_notes   text,                          -- what the student asked for
  created_at      timestamptz not null default now(),
  check (ends_on >= starts_on)
);

create table study_plan_items (
  id                 uuid primary key default gen_random_uuid(),
  plan_id            uuid not null references study_plans(id) on delete cascade,
  assessment_id      uuid references assessments(id) on delete set null,
  course_id          uuid references courses(id) on delete set null,
  title              text not null,
  starts_at          timestamptz not null,
  ends_at            timestamptz not null,
  estimated_minutes  int,
  priority           smallint check (priority between 1 and 5),   -- 1 = highest
  reason             text,                                        -- PLN-03 explanation
  is_estimate        boolean not null default true,               -- PLN-05
  is_done            boolean not null default false,
  check (ends_at > starts_at)
);

-- ---------- Enrollment with approval ----------------------------------
create table enrollment_proposals (
  id             uuid primary key default gen_random_uuid(),
  student_id     uuid not null references students(id) on delete cascade,
  semester_id    uuid not null references semesters(id) on delete cascade,
  status         proposal_status not null default 'draft',
  created_by     actor_type not null default 'agent',
  total_credits  int not null default 0,
  proposal_hash  text,                 -- fingerprint of semester + exact course list
  validation     jsonb,                -- last validation result
  validated_at   timestamptz,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table enrollment_proposal_items (
  id            uuid primary key default gen_random_uuid(),
  proposal_id   uuid not null references enrollment_proposals(id) on delete cascade,
  offering_id   uuid not null references offerings(id) on delete cascade,
  reason        text,                  -- why the agent recommends it (ENR-03)
  result        item_result not null default 'pending',
  result_message text,
  unique (proposal_id, offering_id)
);

-- Approval is tied to the exact proposal_hash. If the list changes,
-- the hash changes and the old approval no longer counts.
create table enrollment_approvals (
  id             uuid primary key default gen_random_uuid(),
  proposal_id    uuid not null references enrollment_proposals(id) on delete cascade,
  student_id     uuid not null references students(id) on delete cascade,
  proposal_hash  text not null,
  approved_at    timestamptz not null default now()
);

-- One submission per approval; idempotency_key blocks double clicks.
create table enrollment_requests (
  id                       uuid primary key default gen_random_uuid(),
  proposal_id              uuid not null references enrollment_proposals(id) on delete cascade,
  approval_id              uuid not null unique references enrollment_approvals(id),
  idempotency_key          text not null unique,
  connector                text not null default 'mock',
  status                   request_status not null default 'pending',
  external_transaction_id  text,
  response                 jsonb,
  submitted_at             timestamptz not null default now(),
  completed_at             timestamptz
);

-- ---------- Audit log (append-only) -----------------------------------
create table action_logs (
  id           bigint generated always as identity primary key,
  actor_type   actor_type not null,
  actor_id     uuid,
  action       text not null,              -- e.g. proposal.validated, enrollment.submitted
  entity_type  text,
  entity_id    uuid,
  approval_id  uuid,
  request_id   uuid,
  outcome      text,                       -- success | blocked | failed | ...
  details      jsonb not null default '{}',
  created_at   timestamptz not null default now()
);

-- ---------- Indexes ---------------------------------------------------
create index on programs (institution_id);
create index on semesters (institution_id);
create index on courses (institution_id);
create index on course_prerequisites (prerequisite_course_id);
create index on offerings (semester_id);
create index on offering_meetings (offering_id);
create index on students (institution_id);
create index on enrollments (student_id);
create index on enrollments (offering_id);
create index on assessments (offering_id, due_at);
create index on assessments (student_id, due_at);
create index on documents (course_id);
create index on document_chunks (document_id);
create index on document_chunks (course_id);
create index on document_chunks using hnsw (embedding vector_cosine_ops);
create index on document_chunks using gin (content_tsv);
create index on conversations (student_id, updated_at desc);
create index on messages (conversation_id, created_at);
create index on notes (student_id);
create index on study_availability (student_id);
create index on study_plans (student_id, created_at desc);
create index on study_plan_items (plan_id, starts_at);
create index on enrollment_proposals (student_id);
create index on enrollment_proposal_items (proposal_id);
create index on enrollment_approvals (proposal_id);
create index on enrollment_requests (proposal_id);
create index on action_logs (entity_type, entity_id);
create index on action_logs (created_at desc);

-- ---------- Lock the public API -----------------------------------------
-- RLS on, no policies: the anon key gets nothing, the backend's
-- service-role key bypasses RLS.
do $$
declare t text;
begin
  foreach t in array array[
    'institutions','programs','semesters','courses','course_prerequisites','offerings',
    'offering_meetings','students','enrollments','assessments','documents','document_chunks',
    'conversations','messages','notes','study_availability','study_plans','study_plan_items',
    'enrollment_proposals','enrollment_proposal_items','enrollment_approvals',
    'enrollment_requests','action_logs']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;
