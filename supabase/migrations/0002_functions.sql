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
