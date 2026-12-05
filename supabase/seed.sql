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
