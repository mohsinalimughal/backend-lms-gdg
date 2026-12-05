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
