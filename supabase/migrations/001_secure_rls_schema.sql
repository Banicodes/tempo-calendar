-- Tempo Calendar v4.0.2 — Hardened Realtime Schema with Strict Row-Level Security
-- Every row is strictly isolated to auth.uid(). PUBLIC and anon access are REVOKED.

create extension if not exists "pgcrypto";

create or replace function public.handle_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = pg_catalog.now();
  return new;
end;
$$;

revoke execute on function public.handle_updated_at() from public, anon;

create table if not exists public.tempo_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 300),
  start_at timestamptz not null,
  end_at timestamptz not null,
  tz text not null default 'UTC' check (char_length(tz) <= 64),
  category text not null default 'focus' check (char_length(category) <= 40),
  location text not null default '' check (char_length(location) <= 200),
  notes text not null default '' check (char_length(notes) <= 4000),
  recurrence text not null default 'none' check (char_length(recurrence) <= 40),
  deleted boolean not null default false,
  updated_at timestamptz not null default now(),
  constraint chk_events_time_order check (end_at >= start_at)
);

create table if not exists public.tempo_tasks (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 300),
  duration_mins int not null default 30 check (duration_mins > 0 and duration_mins <= 1440),
  category text not null default 'focus' check (char_length(category) <= 40),
  priority text not null default 'P2' check (priority in ('P1', 'P2', 'P3', 'P4')),
  recurrence text not null default 'none' check (char_length(recurrence) <= 40),
  streak int not null default 0 check (streak >= 0),
  mit boolean not null default false,
  done boolean not null default false,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.tempo_focus_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 300),
  logged_date date not null default current_date,
  minutes int not null check (minutes > 0 and minutes <= 1440),
  category text not null default 'focus' check (char_length(category) <= 40),
  mode text not null default 'pomodoro' check (char_length(mode) <= 40),
  pomodoros int not null default 0 check (pomodoros >= 0),
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.tempo_reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 200),
  config jsonb not null default '{}'::jsonb check (jsonb_typeof(config) = 'object'),
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

create index if not exists idx_events_user_updated on public.tempo_events(user_id, updated_at);
create index if not exists idx_tasks_user_updated on public.tempo_tasks(user_id, updated_at);
create index if not exists idx_logs_user_date on public.tempo_focus_logs(user_id, logged_date);
create index if not exists idx_logs_user_updated on public.tempo_focus_logs(user_id, updated_at);
create index if not exists idx_reports_user_updated on public.tempo_reports(user_id, updated_at);

drop trigger if exists trg_events_updated on public.tempo_events;
create trigger trg_events_updated before insert or update on public.tempo_events for each row execute function public.handle_updated_at();
drop trigger if exists trg_tasks_updated on public.tempo_tasks;
create trigger trg_tasks_updated before insert or update on public.tempo_tasks for each row execute function public.handle_updated_at();
drop trigger if exists trg_logs_updated on public.tempo_focus_logs;
create trigger trg_logs_updated before insert or update on public.tempo_focus_logs for each row execute function public.handle_updated_at();
drop trigger if exists trg_reports_updated on public.tempo_reports;
create trigger trg_reports_updated before insert or update on public.tempo_reports for each row execute function public.handle_updated_at();

do $$
declare tbl text;
begin
  foreach tbl in array array['tempo_events','tempo_tasks','tempo_focus_logs','tempo_reports'] loop
    execute format('revoke all on table public.%I from public, anon;', tbl);
    execute format('grant select, insert, update on table public.%I to authenticated;', tbl);
    execute format('alter table public.%I enable row level security;', tbl);
    execute format('drop policy if exists "owner_all" on public.%I;', tbl);
    execute format(
      'create policy "owner_all" on public.%I for all to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);',
      tbl
    );
  end loop;
end $$;

do $$
declare tbl text;
begin
  foreach tbl in array array['tempo_events','tempo_tasks','tempo_focus_logs','tempo_reports'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = tbl
    ) then
      execute format('alter publication supabase_realtime add table public.%I;', tbl);
    end if;
  end loop;
end $$;
