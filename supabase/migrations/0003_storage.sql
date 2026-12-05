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
