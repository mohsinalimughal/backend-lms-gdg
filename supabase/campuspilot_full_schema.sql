-- CampusPilot: full schema + demo data in ONE file (0001-0004 + seed). Paste into Supabase SQL Editor and Run once on an empty project.

-- >>>>>>>>>> migrations/0001_schema.sql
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

-- >>>>>>>>>> migrations/0002_functions.sql
-- =====================================================================
-- CampusPilot MVP - file 2 of 4: mock LMS, enrollment rules, search, views
--
-- The backend calls these with supabase.rpc(...):
--   validate_enrollment_proposal(proposal_id)
--   approve_enrollment_proposal(proposal_id, student_id)
--   submit_enrollment_proposal(proposal_id, student_id, idempotency_key)
--   check_course_eligibility(student_id, course_id)
--   match_document_chunks(query_embedding, course_id, match_count)
--   search_document_chunks_text(course_id, query, match_count)
-- =====================================================================

-- ---------- Small helpers --------------------------------------------
create or replace function set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

create trigger trg_conversations_updated before update on conversations
  for each row execute function set_updated_at();
create trigger trg_proposals_updated before update on enrollment_proposals
  for each row execute function set_updated_at();

-- Audit log cannot be edited or deleted
create or replace function block_log_changes() returns trigger
language plpgsql as $$
begin
  raise exception 'action_logs is append-only';
end $$;

create trigger trg_action_logs_readonly before update or delete on action_logs
  for each row execute function block_log_changes();

create or replace function log_action(
  p_actor_type actor_type, p_actor_id uuid, p_action text,
  p_entity_type text, p_entity_id uuid, p_outcome text,
  p_details jsonb default '{}', p_approval_id uuid default null, p_request_id uuid default null
) returns void
language sql as $$
  insert into action_logs (actor_type, actor_id, action, entity_type, entity_id,
                           outcome, details, approval_id, request_id)
  values (p_actor_type, p_actor_id, p_action, p_entity_type, p_entity_id,
          p_outcome, coalesce(p_details, '{}'), p_approval_id, p_request_id);
$$;

-- Fingerprint of "this semester + exactly these sections"
create or replace function compute_proposal_hash(p_proposal_id uuid) returns text
language sql stable as $$
  select md5(p.semester_id::text || ':' ||
             coalesce(string_agg(i.offering_id::text, ',' order by i.offering_id), ''))
  from enrollment_proposals p
  left join enrollment_proposal_items i on i.proposal_id = p.id
  where p.id = p_proposal_id
  group by p.semester_id;
$$;

-- Any change to the course list resets the proposal to draft,
-- so a previous approval stops counting (PRD section 8).
create or replace function on_proposal_items_change() returns trigger
language plpgsql as $$
declare
  v_pid uuid := coalesce(new.proposal_id, old.proposal_id);
  v_status proposal_status;
begin
  -- result updates written during submission are allowed
  if tg_op = 'UPDATE' and new.offering_id = old.offering_id
     and new.proposal_id = old.proposal_id then
    return new;
  end if;

  select status into v_status from enrollment_proposals where id = v_pid;
  if v_status in ('submitted','completed','partially_completed','rejected','failed','cancelled') then
    raise exception 'Proposal % is %, its courses can no longer be changed', v_pid, v_status;
  end if;

  update enrollment_proposals p
     set status = 'draft',
         proposal_hash = null,
         validation = null,
         validated_at = null,
         total_credits = coalesce((
           select sum(c.credits) from enrollment_proposal_items i
           join offerings o on o.id = i.offering_id
           join courses c on c.id = o.course_id
           where i.proposal_id = v_pid), 0)
   where p.id = v_pid;
  return coalesce(new, old);
end $$;

create trigger trg_proposal_items_change
  after insert or update or delete on enrollment_proposal_items
  for each row execute function on_proposal_items_change();

-- ---------- Eligibility ----------------------------------------------
-- Has the student passed this course?
create or replace function has_passed_course(p_student_id uuid, p_course_id uuid) returns boolean
language sql stable as $$
  select exists (
    select 1
    from enrollments e
    join offerings o on o.id = e.offering_id
    join students s on s.id = e.student_id
    join institutions inst on inst.id = s.institution_id
    where e.student_id = p_student_id
      and o.course_id = p_course_id
      and e.status = 'completed'
      and e.grade = any (inst.passing_grades)
  );
$$;

-- Used for course recommendations (ENR-03). Returns eligible + missing prerequisites.
create or replace function check_course_eligibility(p_student_id uuid, p_course_id uuid)
returns jsonb
language sql stable as $$
  select jsonb_build_object(
    'course_id', c.id,
    'course_code', c.code,
    'already_passed', has_passed_course(p_student_id, c.id),
    'missing_prerequisites', coalesce((
        select jsonb_agg(pc.code order by pc.code)
        from course_prerequisites cp
        join courses pc on pc.id = cp.prerequisite_course_id
        where cp.course_id = c.id
          and not has_passed_course(p_student_id, pc.id)), '[]'::jsonb),
    'eligible', not has_passed_course(p_student_id, c.id) and not exists (
        select 1 from course_prerequisites cp
        where cp.course_id = c.id
          and not has_passed_course(p_student_id, cp.prerequisite_course_id))
  )
  from courses c where c.id = p_course_id;
$$;

-- Checks a proposal without changing anything (ENR-04).
create or replace function check_enrollment_proposal(p_proposal_id uuid) returns jsonb
language plpgsql stable as $$
declare
  p            enrollment_proposals%rowtype;
  v_max        int;
  v_items      jsonb := '[]'::jsonb;
  v_problems   jsonb := '[]'::jsonb;
  v_total      int := 0;
  r            record;
  v_item_prob  jsonb;
  v_missing    jsonb;
begin
  select * into p from enrollment_proposals where id = p_proposal_id;
  if not found then
    return jsonb_build_object('ok', false, 'problems', jsonb_build_array('Proposal not found'));
  end if;

  select inst.max_credits_per_semester into v_max
  from students s join institutions inst on inst.id = s.institution_id
  where s.id = p.student_id;

  if not exists (select 1 from enrollment_proposal_items where proposal_id = p.id) then
    v_problems := v_problems || jsonb_build_array('Proposal has no courses');
  end if;

  for r in
    select i.offering_id, o.semester_id, o.status, o.capacity, o.seats_taken, o.section,
           c.id as course_id, c.code, c.title, c.credits
    from enrollment_proposal_items i
    join offerings o on o.id = i.offering_id
    join courses c on c.id = o.course_id
    where i.proposal_id = p.id
    order by c.code
  loop
    v_item_prob := '[]'::jsonb;
    v_total := v_total + r.credits;

    if r.semester_id <> p.semester_id then
      v_item_prob := v_item_prob || jsonb_build_array('Section is not in the selected semester');
    end if;
    if r.status <> 'open' then
      v_item_prob := v_item_prob || jsonb_build_array('Section is ' || r.status);
    end if;
    if r.seats_taken >= r.capacity then
      v_item_prob := v_item_prob || jsonb_build_array('Section is full');
    end if;
    if has_passed_course(p.student_id, r.course_id) then
      v_item_prob := v_item_prob || jsonb_build_array('Course already passed');
    end if;
    if exists (select 1 from enrollments e join offerings o2 on o2.id = e.offering_id
               where e.student_id = p.student_id and o2.course_id = r.course_id
                 and o2.semester_id = p.semester_id and e.status in ('enrolled','pending')) then
      v_item_prob := v_item_prob || jsonb_build_array('Already enrolled in this course for the semester');
    end if;

    v_missing := check_course_eligibility(p.student_id, r.course_id) -> 'missing_prerequisites';
    if jsonb_array_length(v_missing) > 0 then
      v_item_prob := v_item_prob || jsonb_build_array(
        'Missing prerequisites: ' || (select string_agg(x, ', ') from jsonb_array_elements_text(v_missing) x));
    end if;

    -- two sections of the same course
    if (select count(*) from enrollment_proposal_items i2 join offerings o2 on o2.id = i2.offering_id
        where i2.proposal_id = p.id and o2.course_id = r.course_id) > 1 then
      v_item_prob := v_item_prob || jsonb_build_array('More than one section of this course selected');
    end if;

    -- timetable clash with another selected section
    if exists (
      select 1
      from offering_meetings m1
      join enrollment_proposal_items i2 on i2.proposal_id = p.id and i2.offering_id <> r.offering_id
      join offering_meetings m2 on m2.offering_id = i2.offering_id
      where m1.offering_id = r.offering_id
        and m1.day_of_week = m2.day_of_week
        and m1.start_time < m2.end_time and m2.start_time < m1.end_time) then
      v_item_prob := v_item_prob || jsonb_build_array(
        'Timetable clash with: ' || (
          select string_agg(distinct c2.code, ', ')
          from offering_meetings m1
          join enrollment_proposal_items i2 on i2.proposal_id = p.id and i2.offering_id <> r.offering_id
          join offering_meetings m2 on m2.offering_id = i2.offering_id
          join offerings o2 on o2.id = i2.offering_id
          join courses c2 on c2.id = o2.course_id
          where m1.offering_id = r.offering_id
            and m1.day_of_week = m2.day_of_week
            and m1.start_time < m2.end_time and m2.start_time < m1.end_time));
    end if;

    v_items := v_items || jsonb_build_object(
      'offering_id', r.offering_id, 'course_code', r.code, 'title', r.title,
      'section', r.section, 'credits', r.credits,
      'seats_left', greatest(r.capacity - r.seats_taken, 0),
      'ok', jsonb_array_length(v_item_prob) = 0, 'problems', v_item_prob);
  end loop;

  if v_total > v_max then
    v_problems := v_problems || jsonb_build_array(
      format('Total credits %s exceed the limit of %s', v_total, v_max));
  end if;

  return jsonb_build_object(
    'ok', jsonb_array_length(v_problems) = 0
          and not exists (select 1 from jsonb_array_elements(v_items) x where (x->>'ok')::boolean = false),
    'total_credits', v_total,
    'max_credits', v_max,
    'problems', v_problems,
    'items', v_items,
    'proposal_hash', compute_proposal_hash(p.id),
    'checked_at', now());
end $$;

-- Validate and save the result. Only a valid proposal can be approved.
create or replace function validate_enrollment_proposal(p_proposal_id uuid) returns jsonb
language plpgsql as $$
declare
  v_res jsonb;
  v_status proposal_status;
  v_student uuid;
begin
  select status, student_id into v_status, v_student
  from enrollment_proposals where id = p_proposal_id for update;
  if not found then
    raise exception 'Proposal % not found', p_proposal_id;
  end if;
  if v_status not in ('draft','validated','approved') then
    raise exception 'Proposal is %, it cannot be validated again', v_status;
  end if;

  v_res := check_enrollment_proposal(p_proposal_id);

  update enrollment_proposals
     set validation = v_res,
         validated_at = now(),
         total_credits = (v_res->>'total_credits')::int,
         status = case when (v_res->>'ok')::boolean then 'validated' else 'draft' end::proposal_status,
         proposal_hash = case when (v_res->>'ok')::boolean then v_res->>'proposal_hash' end
   where id = p_proposal_id;

  perform log_action('system', null, 'proposal.validated', 'enrollment_proposal', p_proposal_id,
                     case when (v_res->>'ok')::boolean then 'valid' else 'invalid' end, v_res);
  return v_res;
end $$;

-- Student clicks "Approve" (ENR-05). Approval is bound to the exact hash.
create or replace function approve_enrollment_proposal(p_proposal_id uuid, p_student_id uuid)
returns jsonb
language plpgsql as $$
declare
  p enrollment_proposals%rowtype;
  v_approval uuid;
begin
  select * into p from enrollment_proposals where id = p_proposal_id for update;
  if not found or p.student_id <> p_student_id then
    raise exception 'Proposal not found for this student';
  end if;
  if p.status <> 'validated' or p.proposal_hash is null
     or p.proposal_hash <> compute_proposal_hash(p.id) then
    perform log_action('student', p_student_id, 'proposal.approve', 'enrollment_proposal', p.id,
                       'blocked', jsonb_build_object('reason', 'Proposal must be validated first', 'status', p.status));
    return jsonb_build_object('ok', false, 'reason', 'Proposal must be validated (and unchanged) before approval');
  end if;

  insert into enrollment_approvals (proposal_id, student_id, proposal_hash)
  values (p.id, p_student_id, p.proposal_hash)
  returning id into v_approval;

  update enrollment_proposals set status = 'approved' where id = p.id;

  perform log_action('student', p_student_id, 'proposal.approved', 'enrollment_proposal', p.id,
                     'success', jsonb_build_object('proposal_hash', p.proposal_hash), v_approval);
  return jsonb_build_object('ok', true, 'approval_id', v_approval, 'proposal_hash', p.proposal_hash);
end $$;

-- ---------- Mock LMS connector ----------------------------------------
-- Stands in for a real university registration system during the demo.
create schema if not exists mock_lms;

create table mock_lms.registrations (
  id              uuid primary key default gen_random_uuid(),
  transaction_id  text not null unique,
  student_id      uuid not null,
  offering_id     uuid not null,
  status          text not null check (status in ('confirmed', 'rejected')),
  message         text,
  created_at      timestamptz not null default now()
);
alter table mock_lms.registrations enable row level security;

-- Registers one section, taking the seat under a row lock (no race on the last seat).
create or replace function mock_lms.register(p_student_id uuid, p_offering_id uuid)
returns jsonb
language plpgsql as $$
declare
  o offerings%rowtype;
  v_tx text := 'MOCK-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
  v_status text;
  v_msg text;
begin
  select * into o from public.offerings where id = p_offering_id for update;
  if not found then
    v_status := 'rejected'; v_msg := 'Section not found';
  elsif o.status <> 'open' then
    v_status := 'rejected'; v_msg := 'Section is ' || o.status;
  elsif o.seats_taken >= o.capacity then
    v_status := 'rejected'; v_msg := 'Section is full';
  else
    update public.offerings set seats_taken = seats_taken + 1 where id = o.id;
    v_status := 'confirmed'; v_msg := 'Registered';
  end if;

  insert into mock_lms.registrations (transaction_id, student_id, offering_id, status, message)
  values (v_tx, p_student_id, p_offering_id, v_status, v_msg);

  return jsonb_build_object('transaction_id', v_tx, 'offering_id', p_offering_id,
                            'status', v_status, 'message', v_msg);
end $$;

-- Student confirms submission (ENR-06, ENR-07).
-- Safe to call twice with the same idempotency_key: returns the first result.
create or replace function submit_enrollment_proposal(
  p_proposal_id uuid, p_student_id uuid, p_idempotency_key text)
returns jsonb
language plpgsql as $$
declare
  p           enrollment_proposals%rowtype;
  v_existing  enrollment_requests%rowtype;
  v_approval  enrollment_approvals%rowtype;
  v_check     jsonb;
  v_request   uuid;
  r           record;
  v_resp      jsonb;
  v_results   jsonb := '[]'::jsonb;
  v_ok        int := 0;
  v_bad       int := 0;
  v_status    request_status;
  v_verified  boolean;
begin
  -- 1. Same key again -> same answer, nothing runs twice
  select * into v_existing from enrollment_requests where idempotency_key = p_idempotency_key;
  if found then
    return v_existing.response || jsonb_build_object('duplicate', true);
  end if;

  -- 2. Proposal must belong to the student and be approved
  select * into p from enrollment_proposals where id = p_proposal_id for update;
  if not found or p.student_id <> p_student_id then
    raise exception 'Proposal not found for this student';
  end if;

  select * into v_approval from enrollment_approvals
  where proposal_id = p.id and proposal_hash = compute_proposal_hash(p.id)
  order by approved_at desc limit 1;

  if p.status <> 'approved' or v_approval.id is null then
    perform log_action('student', p_student_id, 'enrollment.submit', 'enrollment_proposal', p.id, 'blocked',
                       jsonb_build_object('reason', 'No approval for the current course list', 'status', p.status));
    return jsonb_build_object('ok', false, 'status', 'blocked',
                              'reason', 'The student has not approved this exact course list');
  end if;

  -- 3. Re-check rules right before sending (seats may have changed)
  v_check := check_enrollment_proposal(p.id);

  insert into enrollment_requests (proposal_id, approval_id, idempotency_key, connector)
  values (p.id, v_approval.id, p_idempotency_key, 'mock')
  returning id into v_request;

  update enrollment_proposals set status = 'submitted' where id = p.id;
  perform log_action('student', p_student_id, 'enrollment.submitted', 'enrollment_proposal', p.id,
                     'pending', v_check, v_approval.id, v_request);

  -- 4. Send each section to the connector
  for r in
    select i.id as item_id, i.offering_id,
           (select x from jsonb_array_elements(v_check->'items') x
             where x->>'offering_id' = i.offering_id::text) as chk
    from enrollment_proposal_items i where i.proposal_id = p.id
  loop
    -- Rule problems other than "full" stop this section without calling the LMS;
    -- "full" is left to the LMS so a seat freed meanwhile is not missed.
    if r.chk is not null and exists (
         select 1 from jsonb_array_elements_text(r.chk->'problems') prob
         where prob <> 'Section is full') then
      v_resp := jsonb_build_object('offering_id', r.offering_id, 'status', 'rejected',
                                   'message', 'Blocked by validation: ' || (r.chk->'problems')::text,
                                   'transaction_id', null);
    else
      v_resp := mock_lms.register(p_student_id, r.offering_id);
    end if;

    -- 5. Verify: only trust a confirmation that is really stored in the LMS
    v_verified := v_resp->>'status' = 'confirmed' and exists (
      select 1 from mock_lms.registrations
      where transaction_id = v_resp->>'transaction_id' and status = 'confirmed');

    if v_verified then
      insert into enrollments (student_id, offering_id, status, source, source_transaction_id)
      values (p_student_id, r.offering_id, 'enrolled', 'lms', v_resp->>'transaction_id')
      on conflict (student_id, offering_id)
      do update set status = 'enrolled', source_transaction_id = excluded.source_transaction_id;
      update enrollment_proposal_items set result = 'confirmed', result_message = v_resp->>'message'
       where id = r.item_id;
      v_ok := v_ok + 1;
    else
      update enrollment_proposal_items set result = 'rejected', result_message = v_resp->>'message'
       where id = r.item_id;
      v_bad := v_bad + 1;
    end if;
    v_results := v_results || (v_resp || jsonb_build_object('verified', v_verified));
  end loop;

  v_status := case when v_bad = 0 then 'confirmed'
                   when v_ok = 0 then 'rejected'
                   else 'partially_completed' end;

  v_resp := jsonb_build_object(
    'ok', v_ok > 0, 'status', v_status, 'request_id', v_request,
    'confirmed_count', v_ok, 'rejected_count', v_bad, 'results', v_results);

  update enrollment_requests
     set status = v_status, response = v_resp, completed_at = now(),
         external_transaction_id = (select string_agg(x->>'transaction_id', ',')
                                    from jsonb_array_elements(v_results) x
                                    where x->>'transaction_id' is not null)
   where id = v_request;

  update enrollment_proposals
     set status = case v_status when 'confirmed' then 'completed'
                                when 'rejected' then 'rejected'
                                else 'partially_completed' end::proposal_status
   where id = p.id;

  perform log_action('system', null, 'enrollment.result', 'enrollment_proposal', p.id,
                     v_status::text, v_resp, v_approval.id, v_request);
  return v_resp;
end $$;

-- ---------- Document search (for the agent team) ----------------------
-- Vector search inside one course. similarity: 1 = identical.
create or replace function match_document_chunks(
  query_embedding vector(768), p_course_id uuid, match_count int default 6)
returns table (chunk_id uuid, document_id uuid, document_title text, page_number int,
               slide_number int, heading text, content text, similarity float)
language sql stable as $$
  select ch.id, d.id, d.title, ch.page_number, ch.slide_number, ch.heading, ch.content,
         1 - (ch.embedding <=> query_embedding) as similarity
  from document_chunks ch
  join documents d on d.id = ch.document_id
  where ch.course_id = p_course_id and d.status = 'ready' and ch.embedding is not null
  order by ch.embedding <=> query_embedding
  limit match_count;
$$;

-- Keyword fallback (works even before embeddings exist)
create or replace function search_document_chunks_text(
  p_course_id uuid, p_query text, match_count int default 6)
returns table (chunk_id uuid, document_id uuid, document_title text, page_number int,
               slide_number int, heading text, content text, rank real)
language sql stable as $$
  select ch.id, d.id, d.title, ch.page_number, ch.slide_number, ch.heading, ch.content,
         ts_rank(ch.content_tsv, websearch_to_tsquery('english', p_query)) as rank
  from document_chunks ch
  join documents d on d.id = ch.document_id
  where ch.course_id = p_course_id and d.status = 'ready'
    and ch.content_tsv @@ websearch_to_tsquery('english', p_query)
  order by rank desc
  limit match_count;
$$;

-- ---------- Read views for the API ------------------------------------
-- security_invoker = true keeps RLS in force (anon key still sees nothing)

-- Dashboard: student's current courses
create view v_student_courses with (security_invoker = true) as
select e.student_id, e.id as enrollment_id, e.status as enrollment_status, e.grade,
       s.id as semester_id, s.name as semester_name, s.is_current,
       o.id as offering_id, o.section, o.instructor,
       c.id as course_id, c.code as course_code, c.title as course_title, c.credits,
       c.ai_use_policy
from enrollments e
join offerings o on o.id = e.offering_id
join semesters s on s.id = o.semester_id
join courses c on c.id = o.course_id;

-- Dashboard + planner: every deadline that applies to a student
create view v_student_deadlines with (security_invoker = true) as
select e.student_id, a.id as assessment_id, a.type, a.title, a.due_at, a.weight_percent,
       a.topics, a.instructions, a.source, c.id as course_id, c.code as course_code, c.title as course_title
from assessments a
join offerings o on o.id = a.offering_id
join courses c on c.id = o.course_id
join enrollments e on e.offering_id = o.id and e.status = 'enrolled'
where a.student_id is null
union all
select a.student_id, a.id, a.type, a.title, a.due_at, a.weight_percent,
       a.topics, a.instructions, a.source, c.id, c.code, c.title
from assessments a
left join offerings o on o.id = a.offering_id
left join courses c on c.id = o.course_id
where a.student_id is not null;

-- Enrollment screen: sections offered per semester
create view v_course_catalog with (security_invoker = true) as
select o.id as offering_id, o.semester_id, sem.code as semester_code, sem.name as semester_name,
       c.id as course_id, c.code as course_code, c.title as course_title, c.credits, c.description,
       o.section, o.instructor, o.capacity, o.seats_taken,
       greatest(o.capacity - o.seats_taken, 0) as seats_left, o.status,
       coalesce((select jsonb_agg(jsonb_build_object('day_of_week', m.day_of_week,
                     'start_time', m.start_time, 'end_time', m.end_time, 'room', m.room)
                     order by m.day_of_week, m.start_time)
                 from offering_meetings m where m.offering_id = o.id), '[]') as meetings,
       coalesce((select jsonb_agg(pc.code order by pc.code)
                 from course_prerequisites cp join courses pc on pc.id = cp.prerequisite_course_id
                 where cp.course_id = c.id), '[]') as prerequisites
from offerings o
join courses c on c.id = o.course_id
join semesters sem on sem.id = o.semester_id;

-- ---------- Only the backend may run these ------------------------------
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke execute on all functions in schema public from public, anon, authenticated;
    revoke all on all tables in schema public from anon, authenticated;
    grant execute on all functions in schema public to service_role;
    grant all on all tables in schema public to service_role;
    grant all on all sequences in schema public to service_role;
    revoke usage on schema mock_lms from public, anon, authenticated;
    grant usage on schema mock_lms to service_role;
    grant all on all tables in schema mock_lms to service_role;
    grant execute on all functions in schema mock_lms to service_role;
  end if;
end $$;

-- >>>>>>>>>> migrations/0003_storage.sql
-- =====================================================================
-- CampusPilot MVP - file 3 of 4: storage bucket for PDF / PPTX uploads
-- Private bucket. The backend uploads and creates signed download URLs
-- with the service-role key, so no storage policies are needed.
-- Path convention: <course_id>/<document_id>.<pdf|pptx>
-- =====================================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'course-documents', 'course-documents', false, 20971520,   -- 20 MB
  array['application/pdf',
        'application/vnd.openxmlformats-officedocument.presentationml.presentation']
)
on conflict (id) do nothing;

-- >>>>>>>>>> migrations/0004_notebooklm_faq.sql
-- =====================================================================
-- CampusPilot MVP - file 4: NotebookLM references + university FAQs
-- NotebookLM ids are stored ONLY from real NotebookLM Enterprise API
-- responses. Nothing here fakes a connection.
-- =====================================================================

create type notebook_sync_status as enum ('not_connected', 'syncing', 'synced', 'failed');

-- One NotebookLM notebook per course (Enterprise API "notebooks" resource)
create table course_notebooks (
  course_id             uuid primary key references courses(id) on delete cascade,
  notebook_name         text,          -- full resource name returned by the API
  notebook_url          text,          -- link for "Open in NotebookLM"
  status                notebook_sync_status not null default 'not_connected',
  audio_overview_status text,          -- as returned by the API, null if never requested
  last_error            text,
  last_synced_at        timestamptz
);

-- Per-file NotebookLM source status (from notebooks.sources.get -> settings.status)
alter table documents
  add column notebooklm_source_name text,
  add column notebooklm_status      text;

-- University FAQ: the assistant may answer only from these rows
create table faqs (
  id              uuid primary key default gen_random_uuid(),
  institution_id  uuid not null references institutions(id) on delete cascade,
  category        text not null,       -- calendar, registration, exams, policies, materials
  question        text not null,
  answer          text not null,
  source_url      text,
  updated_at      timestamptz not null default now()
);
create index on faqs (institution_id, category);
create index on faqs using gin (to_tsvector('english', question || ' ' || answer));

alter table course_notebooks enable row level security;
alter table faqs enable row level security;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all on course_notebooks, faqs from anon, authenticated;
    grant all on course_notebooks, faqs to service_role;
  end if;
end $$;

-- >>>>>>>>>> seed.sql
-- =====================================================================
-- CampusPilot MVP - file 4 of 4: small demo data (one fictional student)
-- All data is made up. Deadlines are set relative to now() so the demo
-- always shows upcoming work. Safe to re-run: it deletes the demo
-- institution first (everything else cascades).
--
-- Fixed ids the frontend / agent team can hardcode:
--   student      00000000-0000-0000-0000-000000000001  (Ayesha Khan)
--   institution  00000000-0000-0000-0000-0000000000a1
--   Fall 2026    00000000-0000-0000-0000-0000000000f1  (current)
--   Spring 2027  00000000-0000-0000-0000-0000000000f2  (next, for enrollment)
--   CS201        00000000-0000-0000-0000-0000000000c1  (current course 1)
--   CS210        00000000-0000-0000-0000-0000000000c2  (current course 2)
-- =====================================================================
begin;

delete from mock_lms.registrations where student_id = '00000000-0000-0000-0000-000000000001';
delete from institutions where id = '00000000-0000-0000-0000-0000000000a1';

insert into institutions (id, name, timezone, max_credits_per_semester)
values ('00000000-0000-0000-0000-0000000000a1', 'Demo University (fictional)', 'Asia/Karachi', 18);

insert into programs (id, institution_id, code, name, required_credits)
values ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000a1',
        'BSCS', 'BS Computer Science', 133);

insert into semesters (id, institution_id, code, name, starts_on, ends_on,
                       enrollment_opens_at, enrollment_closes_at, is_current) values
('00000000-0000-0000-0000-0000000000f0', '00000000-0000-0000-0000-0000000000a1', 'SP26', 'Spring 2026',
 '2026-02-01', '2026-06-15', null, null, false),
('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000a1', 'FA26', 'Fall 2026',
 '2026-09-01', '2027-01-15', null, null, true),
('00000000-0000-0000-0000-0000000000f2', '00000000-0000-0000-0000-0000000000a1', 'SP27', 'Spring 2027',
 '2027-02-01', '2027-06-15', now() - interval '1 day', now() + interval '60 days', false);

-- Courses: 2 passed, 2 current, 5 offered next semester
insert into courses (id, institution_id, code, title, credits, description, ai_use_policy) values
('00000000-0000-0000-0000-0000000000c5', '00000000-0000-0000-0000-0000000000a1', 'CS101', 'Programming Fundamentals', 3, 'Intro to programming in Python.', null),
('00000000-0000-0000-0000-0000000000c6', '00000000-0000-0000-0000-0000000000a1', 'MTH101', 'Calculus I', 3, 'Limits, derivatives, integrals.', null),
('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'CS201', 'Data Structures', 3,
 'Arrays, linked lists, stacks, queues, trees and hashing.',
 'AI may explain concepts and give hints. Students must write their own code.'),
('00000000-0000-0000-0000-0000000000c2', '00000000-0000-0000-0000-0000000000a1', 'CS210', 'Database Systems', 3,
 'ER modelling, normalization and SQL.',
 'AI may explain concepts and review your attempt. Do not submit AI-written answers.'),
('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000a1', 'CS220', 'Object-Oriented Programming', 3, 'Classes, inheritance, polymorphism.', null),
('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000a1', 'MTH201', 'Linear Algebra', 3, 'Vectors, matrices, eigenvalues.', null),
('00000000-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-0000000000a1', 'CS230', 'Web Development', 3, 'HTML, CSS, JavaScript and APIs.', null),
('00000000-0000-0000-0000-0000000000d4', '00000000-0000-0000-0000-0000000000a1', 'CS240', 'Software Engineering', 3, 'Requirements, design, testing.', null),
('00000000-0000-0000-0000-0000000000d5', '00000000-0000-0000-0000-0000000000a1', 'CS301', 'Design and Analysis of Algorithms', 3, 'Sorting, graphs, dynamic programming.', null);

insert into course_prerequisites (course_id, prerequisite_course_id) values
('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000c5'),  -- CS201 <- CS101
('00000000-0000-0000-0000-0000000000c2', '00000000-0000-0000-0000-0000000000c5'),  -- CS210 <- CS101
('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000c5'),  -- CS220 <- CS101
('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000c6'),  -- MTH201 <- MTH101
('00000000-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-0000000000c5'),  -- CS230 <- CS101
('00000000-0000-0000-0000-0000000000d4', '00000000-0000-0000-0000-0000000000c5'),  -- CS240 <- CS101
('00000000-0000-0000-0000-0000000000d5', '00000000-0000-0000-0000-0000000000c1');  -- CS301 <- CS201 (still in progress)

-- Sections
insert into offerings (id, course_id, semester_id, section, instructor, capacity, seats_taken, status) values
-- Spring 2026 (already passed)
('00000000-0000-0000-0000-00000000e001', '00000000-0000-0000-0000-0000000000c5', '00000000-0000-0000-0000-0000000000f0', 'A', 'Dr. Sana Malik', 40, 38, 'closed'),
('00000000-0000-0000-0000-00000000e002', '00000000-0000-0000-0000-0000000000c6', '00000000-0000-0000-0000-0000000000f0', 'A', 'Mr. Bilal Ahmed', 40, 40, 'closed'),
-- Fall 2026 (current)
('00000000-0000-0000-0000-00000000e011', '00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000f1', 'A', 'Dr. Hina Raza', 40, 36, 'closed'),
('00000000-0000-0000-0000-00000000e012', '00000000-0000-0000-0000-0000000000c2', '00000000-0000-0000-0000-0000000000f1', 'B', 'Mr. Usman Tariq', 40, 33, 'closed'),
-- Spring 2027 (enrollment demo)
('00000000-0000-0000-0000-00000000e021', '00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000f2', 'A', 'Dr. Hina Raza', 35, 20, 'open'),   -- eligible
('00000000-0000-0000-0000-00000000e022', '00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000f2', 'A', 'Mr. Bilal Ahmed', 35, 12, 'open'), -- eligible
('00000000-0000-0000-0000-00000000e023', '00000000-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-0000000000f2', 'A', 'Ms. Fatima Noor', 30, 30, 'open'), -- FULL
('00000000-0000-0000-0000-00000000e024', '00000000-0000-0000-0000-0000000000d4', '00000000-0000-0000-0000-0000000000f2', 'A', 'Mr. Usman Tariq', 35, 10, 'open'), -- clashes with CS220
('00000000-0000-0000-0000-00000000e025', '00000000-0000-0000-0000-0000000000d5', '00000000-0000-0000-0000-0000000000f2', 'A', 'Dr. Sana Malik', 35, 5, 'open');   -- not eligible (needs CS201)

-- Weekly times (0=Sun, 1=Mon ... 6=Sat)
insert into offering_meetings (offering_id, day_of_week, start_time, end_time, room) values
('00000000-0000-0000-0000-00000000e011', 1, '09:00', '10:30', 'R-101'),
('00000000-0000-0000-0000-00000000e011', 3, '09:00', '10:30', 'R-101'),
('00000000-0000-0000-0000-00000000e012', 2, '11:00', '12:30', 'Lab-2'),
('00000000-0000-0000-0000-00000000e012', 4, '11:00', '12:30', 'Lab-2'),
('00000000-0000-0000-0000-00000000e021', 1, '09:00', '10:30', 'R-204'),
('00000000-0000-0000-0000-00000000e021', 3, '09:00', '10:30', 'R-204'),
('00000000-0000-0000-0000-00000000e022', 2, '11:00', '12:30', 'R-110'),
('00000000-0000-0000-0000-00000000e022', 4, '11:00', '12:30', 'R-110'),
('00000000-0000-0000-0000-00000000e023', 2, '14:00', '15:30', 'Lab-1'),
('00000000-0000-0000-0000-00000000e023', 4, '14:00', '15:30', 'Lab-1'),
('00000000-0000-0000-0000-00000000e024', 1, '10:00', '11:30', 'R-301'),
('00000000-0000-0000-0000-00000000e024', 3, '10:00', '11:30', 'R-301'),
('00000000-0000-0000-0000-00000000e025', 5, '09:00', '12:00', 'R-105');

-- The demo student
insert into students (id, institution_id, program_id, full_name, university_id, email, current_semester_id)
values ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000a1',
        '00000000-0000-0000-0000-0000000000b1', 'Ayesha Khan', 'DU-2025-0142',
        'ayesha.khan@demo.example', '00000000-0000-0000-0000-0000000000f1');

insert into enrollments (student_id, offering_id, status, grade, source_transaction_id) values
('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000e001', 'completed', 'B+', 'MOCK-HIST-001'),
('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000e002', 'completed', 'A-', 'MOCK-HIST-002'),
('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000e011', 'enrolled', null, 'MOCK-HIST-003'),
('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000e012', 'enrolled', null, 'MOCK-HIST-004');

-- Deadlines: 3 quizzes, 1 assignment, 1 midterm
insert into assessments (offering_id, type, title, instructions, topics, due_at, weight_percent) values
('00000000-0000-0000-0000-00000000e011', 'quiz', 'Quiz 1: Linked Lists',
 'In-class quiz, 20 minutes, covers lectures 3-5.', array['linked lists','pointers'],
 date_trunc('hour', now()) + interval '3 days', 5),
('00000000-0000-0000-0000-00000000e011', 'assignment', 'Assignment 2: Binary Search Tree',
 'Implement insert, search and in-order traversal for a BST in Python. Part B: explain the time complexity of each operation. Submit a .py file and a one-page PDF.',
 array['binary search tree','recursion','time complexity'],
 date_trunc('hour', now()) + interval '6 days', 10),
('00000000-0000-0000-0000-00000000e011', 'midterm', 'Midterm Exam',
 'Covers lectures 1-8: arrays, linked lists, stacks, queues, trees.',
 array['arrays','linked lists','stacks','queues','trees'],
 date_trunc('hour', now()) + interval '14 days', 25),
('00000000-0000-0000-0000-00000000e012', 'quiz', 'Quiz 2: Normalization',
 'Online quiz on 1NF, 2NF, 3NF and functional dependencies.', array['normalization','functional dependencies'],
 date_trunc('hour', now()) + interval '4 days', 5),
('00000000-0000-0000-0000-00000000e012', 'quiz', 'Quiz 3: SQL Joins',
 'Write queries using INNER, LEFT and self joins.', array['sql','joins'],
 date_trunc('hour', now()) + interval '10 days', 5);

-- Free study time: weekdays 7-9 PM, Saturday 10 AM - 1 PM
insert into study_availability (student_id, day_of_week, start_time, end_time)
select '00000000-0000-0000-0000-000000000001'::uuid, d, '19:00'::time, '21:00'::time from generate_series(1, 5) d
union all
select '00000000-0000-0000-0000-000000000001'::uuid, 6, '10:00'::time, '13:00'::time;

-- University FAQ (fictional policies; needs migration 0004)
insert into faqs (institution_id, category, question, answer) values
('00000000-0000-0000-0000-0000000000a1', 'registration', 'How many credits can I take in one semester?',
 'The normal maximum is 18 credit hours per semester. Taking more needs written approval from your program coordinator.'),
('00000000-0000-0000-0000-0000000000a1', 'registration', 'When does Spring 2027 course registration close?',
 'Online registration for Spring 2027 closes 60 days after it opens. Check the Course Enrollment page for the exact date.'),
('00000000-0000-0000-0000-0000000000a1', 'exams', 'What happens if I miss a midterm?',
 'Submit a make-up request with supporting documents to your course instructor within 3 working days of the exam.'),
('00000000-0000-0000-0000-0000000000a1', 'policies', 'What is the minimum attendance requirement?',
 'Students need at least 75% attendance in each course to sit the final exam.'),
('00000000-0000-0000-0000-0000000000a1', 'policies', 'Can I use AI tools for assignments?',
 'Each course sets its own AI-use rule. CampusPilot shows the rule for your course and gives hints, not full solutions.');

-- NotebookLM starts as not connected for each current course
insert into course_notebooks (course_id) values
('00000000-0000-0000-0000-0000000000c1'), ('00000000-0000-0000-0000-0000000000c2');

commit;
