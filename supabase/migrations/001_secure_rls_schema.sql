-- Tempo Calendar v4.0.5 — Strict Multi-Tenant RLS Schema
-- Every table isolates rows by auth.uid() = user_id.
-- Hard DELETE is revoked; app uses soft-delete tombstones (deleted = true).
-- Idempotent for both fresh installs and upgrades from v4.0.x.

create extension if not exists "pgcrypto";

create or replace function public.handle_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' then
    if new.id is distinct from old.id then
      raise exception 'Primary key id is immutable';
    end if;
  end if;
  new.updated_at = pg_catalog.now();
  return new;
end;
$$;

revoke execute on function public.handle_updated_at() from public, anon;
grant execute on function public.handle_updated_at() to service_role;

-- Helper: returns true when text contains at least one visible (non-whitespace, non-control, non-zero-width) char
create or replace function public.has_visible_text(val text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select val is not null
     and pg_catalog.regexp_replace(
           val,
           E'[\\x01-\\x1F\\x7F\\u00A0\\u200B-\\u200F\\u2028-\\u202F\\u2060\\u2800\\u3164\\uFEFF\\s]+',
           '',
           'g'
         ) <> '';
$$;

revoke execute on function public.has_visible_text(text) from public, anon;
grant execute on function public.has_visible_text(text) to authenticated, service_role;

-- 1. Events
create table if not exists public.tempo_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  title text not null check (char_length(btrim(title)) between 1 and 300 and public.has_visible_text(title)),
  start_at timestamptz not null check (
    isfinite(start_at)
    and start_at >= '1970-01-01T00:00:00Z'::timestamptz
    and start_at <= '2100-01-01T00:00:00Z'::timestamptz
  ),
  end_at timestamptz not null check (
    isfinite(end_at)
    and end_at >= start_at
    and end_at <= '2100-01-01T00:00:00Z'::timestamptz
    and end_at <= start_at + interval '366 days'
  ),
  tz text not null default 'UTC' check (char_length(btrim(tz)) between 1 and 64),
  category text not null default 'focus' check (char_length(btrim(category)) between 1 and 40),
  location text not null default '' check (char_length(location) <= 200),
  notes text not null default '' check (char_length(notes) <= 4000),
  recurrence text not null default 'none' check (recurrence in ('none', 'daily', 'weekly')),
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

-- 2. Tasks
create table if not exists public.tempo_tasks (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  title text not null check (char_length(btrim(title)) between 1 and 300 and public.has_visible_text(title)),
  duration_mins int not null default 30 check (duration_mins between 1 and 1440),
  category text not null default 'focus' check (char_length(btrim(category)) between 1 and 40),
  priority text not null default 'P2' check (priority in ('P1', 'P2', 'P3', 'P4')),
  recurrence text not null default 'none' check (recurrence in ('none', 'daily', 'weekly')),
  streak int not null default 0 check (streak between 0 and 100000),
  last_completed_date date check (last_completed_date is null or last_completed_date between date '1970-01-01' and date '2100-12-31'),
  mit boolean not null default false,
  done boolean not null default false,
  deleted boolean not null default false,
  created_at timestamptz not null default now() check (
    isfinite(created_at)
    and created_at >= '1970-01-01T00:00:00Z'::timestamptz
    and created_at <= '2100-01-01T00:00:00Z'::timestamptz
  ),
  updated_at timestamptz not null default now()
);

alter table public.tempo_tasks add column if not exists last_completed_date date;
alter table public.tempo_tasks add column if not exists created_at timestamptz not null default now();

-- 3. Focus Logs
create table if not exists public.tempo_focus_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  title text not null check (char_length(btrim(title)) between 1 and 300 and public.has_visible_text(title)),
  logged_date date not null default current_date check (logged_date between date '1970-01-01' and date '2100-12-31'),
  minutes int not null check (minutes between 1 and 1440),
  category text not null default 'focus' check (char_length(btrim(category)) between 1 and 40),
  mode text not null default 'pomodoro' check (char_length(btrim(mode)) between 1 and 40),
  pomodoros int not null default 0 check (pomodoros between 0 and 1000),
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

-- 4. Custom Programmable Reports
create table if not exists public.tempo_reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  title text not null check (char_length(btrim(title)) between 1 and 200 and public.has_visible_text(title)),
  config jsonb not null check (jsonb_typeof(config) = 'object' and octet_length(config::text) <= 2048),
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

-- Idempotent upgrade constraints for existing v4.0.x tables (NOT VALID avoids blocking on legacy rows while enforcing all new/updated writes)
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'chk_events_v405_bounds' and conrelid = 'public.tempo_events'::regclass) then
    alter table public.tempo_events
      add constraint chk_events_v405_bounds
      check (
        public.has_visible_text(title)
        and isfinite(start_at) and isfinite(end_at)
        and start_at >= '1970-01-01T00:00:00Z'::timestamptz
        and start_at <= '2100-01-01T00:00:00Z'::timestamptz
        and end_at >= start_at
        and end_at <= '2100-01-01T00:00:00Z'::timestamptz
        and end_at <= start_at + interval '366 days'
        and recurrence in ('none', 'daily', 'weekly')
      ) not valid;
  end if;

  if not exists (select 1 from pg_constraint where conname = 'chk_tasks_v405_bounds' and conrelid = 'public.tempo_tasks'::regclass) then
    alter table public.tempo_tasks
      add constraint chk_tasks_v405_bounds
      check (
        public.has_visible_text(title)
        and streak between 0 and 100000
        and recurrence in ('none', 'daily', 'weekly')
        and (last_completed_date is null or (last_completed_date >= date '1970-01-01' and last_completed_date <= date '2100-12-31'))
        and isfinite(created_at)
        and created_at >= '1970-01-01T00:00:00Z'::timestamptz
        and created_at <= '2100-01-01T00:00:00Z'::timestamptz
      ) not valid;
  end if;

  if not exists (select 1 from pg_constraint where conname = 'chk_focus_v405_bounds' and conrelid = 'public.tempo_focus_logs'::regclass) then
    alter table public.tempo_focus_logs
      add constraint chk_focus_v405_bounds
      check (
        public.has_visible_text(title)
        and logged_date between date '1970-01-01' and date '2100-12-31'
        and pomodoros between 0 and 1000
      ) not valid;
  end if;

  if not exists (select 1 from pg_constraint where conname = 'chk_reports_v405_bounds' and conrelid = 'public.tempo_reports'::regclass) then
    alter table public.tempo_reports
      add constraint chk_reports_v405_bounds
      check (
        public.has_visible_text(title)
        and jsonb_typeof(config) = 'object'
        and octet_length(config::text) <= 2048
      ) not valid;
  end if;
end $$;

-- Indexes for fast per-user queries (partial indexes for active non-deleted rows)
create index if not exists idx_events_user_start on public.tempo_events(user_id, start_at);
create index if not exists idx_events_user_active_start on public.tempo_events(user_id, start_at) where deleted = false;
create index if not exists idx_events_user_active_end on public.tempo_events(user_id, end_at) where deleted = false;
create index if not exists idx_tasks_user_updated on public.tempo_tasks(user_id, updated_at desc);
create index if not exists idx_tasks_user_active_updated on public.tempo_tasks(user_id, updated_at desc) where deleted = false;
create index if not exists idx_logs_user_date on public.tempo_focus_logs(user_id, logged_date desc);
create index if not exists idx_logs_user_active_date on public.tempo_focus_logs(user_id, logged_date desc) where deleted = false;
create index if not exists idx_reports_user on public.tempo_reports(user_id);
create index if not exists idx_reports_user_updated on public.tempo_reports(user_id, updated_at desc);
create index if not exists idx_reports_user_active_updated on public.tempo_reports(user_id, updated_at desc) where deleted = false;

-- Authoritative server updated_at + immutable id triggers
drop trigger if exists trg_events_updated_at on public.tempo_events;
create trigger trg_events_updated_at before insert or update on public.tempo_events for each row execute function public.handle_updated_at();
drop trigger if exists trg_tasks_updated_at on public.tempo_tasks;
create trigger trg_tasks_updated_at before insert or update on public.tempo_tasks for each row execute function public.handle_updated_at();
drop trigger if exists trg_logs_updated_at on public.tempo_focus_logs;
create trigger trg_logs_updated_at before insert or update on public.tempo_focus_logs for each row execute function public.handle_updated_at();
drop trigger if exists trg_reports_updated_at on public.tempo_reports;
create trigger trg_reports_updated_at before insert or update on public.tempo_reports for each row execute function public.handle_updated_at();

-- Zero anonymous / public access, no hard DELETE, strict RLS per user
do $$
declare tbl text;
begin
  foreach tbl in array array['tempo_events','tempo_tasks','tempo_focus_logs','tempo_reports'] loop
    execute format('revoke all on table public.%I from public, anon, authenticated;', tbl);
    execute format('grant select, insert, update on table public.%I to authenticated, service_role;', tbl);
    execute format('alter table public.%I enable row level security;', tbl);
    execute format('drop policy if exists "owner_all" on public.%I;', tbl);
    execute format('drop policy if exists "owner_select" on public.%I;', tbl);
    execute format('drop policy if exists "owner_insert" on public.%I;', tbl);
    execute format('drop policy if exists "owner_update" on public.%I;', tbl);
    execute format(
      'create policy "owner_select" on public.%I for select to authenticated using ((select auth.uid()) = user_id);',
      tbl
    );
    execute format(
      'create policy "owner_insert" on public.%I for insert to authenticated with check ((select auth.uid()) = user_id);',
      tbl
    );
    execute format(
      'create policy "owner_update" on public.%I for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);',
      tbl
    );
  end loop;
end $$;

-- Enable Supabase Realtime safely (idempotent)
do $$
declare tbl text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach tbl in array array['tempo_events','tempo_tasks','tempo_focus_logs','tempo_reports'] loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = tbl
      ) then
        execute format('alter publication supabase_realtime add table public.%I;', tbl);
      end if;
    end loop;
  end if;
end $$;
