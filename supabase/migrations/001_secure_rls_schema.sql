-- Tempo Calendar v4 — Hardened Realtime Schema with Strict Row-Level Security
-- Every row is strictly isolated to auth.uid(). Anonymous access is REVOKED.

create extension if not exists "pgcrypto";

create or replace function public.handle_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create table if not exists public.tempo_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null,
  start_at timestamptz not null,
  end_at timestamptz not null,
  tz text not null default 'UTC',
  category text not null default 'focus',
  location text not null default '',
  notes text not null default '',
  recurrence text not null default 'none',
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.tempo_tasks (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null,
  duration_mins int not null default 30,
  category text not null default 'focus',
  priority text not null default 'P2',
  recurrence text not null default 'none',
  streak int not null default 0,
  mit boolean not null default false,
  done boolean not null default false,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.tempo_focus_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null,
  logged_date date not null default current_date,
  minutes int not null check (minutes > 0 and minutes <= 1440),
  category text not null default 'focus',
  mode text not null default 'pomodoro',
  pomodoros int not null default 0,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.tempo_reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null,
  config jsonb not null default '{}'::jsonb,
  deleted boolean not null default false,
  updated_at timestamptz not null default now()
);

create index if not exists idx_events_user_updated on public.tempo_events(user_id, updated_at);
create index if not exists idx_tasks_user_updated on public.tempo_tasks(user_id, updated_at);
create index if not exists idx_logs_user_date on public.tempo_focus_logs(user_id, logged_date);
create index if not exists idx_reports_user on public.tempo_reports(user_id);

drop trigger if exists trg_events_updated on public.tempo_events;
create trigger trg_events_updated before update on public.tempo_events for each row execute function public.handle_updated_at();
drop trigger if exists trg_tasks_updated on public.tempo_tasks;
create trigger trg_tasks_updated before update on public.tempo_tasks for each row execute function public.handle_updated_at();
drop trigger if exists trg_logs_updated on public.tempo_focus_logs;
create trigger trg_logs_updated before update on public.tempo_focus_logs for each row execute function public.handle_updated_at();
drop trigger if exists trg_reports_updated on public.tempo_reports;
create trigger trg_reports_updated before update on public.tempo_reports for each row execute function public.handle_updated_at();

do $$
declare tbl text;
begin
  foreach tbl in array array['tempo_events','tempo_tasks','tempo_focus_logs','tempo_reports'] loop
    execute format('revoke all on table public.%I from anon;', tbl);
    execute format('grant select, insert, update, delete on table public.%I to authenticated;', tbl);
    execute format('alter table public.%I enable row level security;', tbl);
    execute format('drop policy if exists "owner_all" on public.%I;', tbl);
    execute format(
      'create policy "owner_all" on public.%I for all to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);',
      tbl
    );
  end loop;
end $$;

alter publication supabase_realtime add table public.tempo_events;
alter publication supabase_realtime add table public.tempo_tasks;
alter publication supabase_realtime add table public.tempo_focus_logs;
alter publication supabase_realtime add table public.tempo_reports;
