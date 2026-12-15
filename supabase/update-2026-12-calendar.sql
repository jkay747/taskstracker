-- Kay2-Do update, December 2026: calendar blocks. Run once in Supabase → SQL Editor.
-- Safe to run again. (Already applied to the taskstracker project on 2026-12-12.)

-- "Put on calendar" asks the nightly 8 PM job to book a block for the task on Google
-- Calendar. The job saves the calendar and event IDs so it can move that exact event,
-- moves a block that passes with the task still open, and after the third miss turns
-- put_on_calendar off and sets needs_decision so Jason decides what to do.
alter table public.tasks
  add column if not exists put_on_calendar boolean not null default false,
  add column if not exists duration_min integer not null default 60 check (duration_min between 5 and 600),
  add column if not exists scheduled_start timestamptz,
  add column if not exists calendar_id text,
  add column if not exists event_id text,
  add column if not exists miss_count integer not null default 0 check (miss_count >= 0),
  add column if not exists needs_decision boolean not null default false;
