-- Tempo Calendar v4.3.0 — Custom Hex Colors, Task Notes, Categories, Preferences & Hardening
-- Idempotent migration safe to run after 001_secure_rls_schema.sql and 002_ai_api_tokens.sql.

-- 1. Optional per-event custom hex color (#RRGGBB) synced across devices & AI
alter table public.tempo_events
  add column if not exists color_hex text
  check (color_hex is null or color_hex ~ '^#[0-9A-Fa-f]{6}$');

-- 2. Optional notes on tasks
alter table public.tempo_tasks
  add column if not exists notes text not null default ''
  check (char_length(notes) <= 4000);

-- 3. Harden has_visible_text (also strip soft hyphen U+00AD and BiDi isolates U+2066-U+2069)
create or replace function public.has_visible_text(val text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select val is not null
     and pg_catalog.regexp_replace(
           val,
           E'[\\x01-\\x1F\\x7F\\u00A0\\u00AD\\u200B-\\u200F\\u2028-\\u202F\\u2060\\u2066-\\u2069\\u2800\\u3164\\uFEFF\\s]+',
           '',
           'g'
         ) <> '';
$$;

-- 4. Lock user_id on UPDATE in handle_updated_at() (defense-in-depth alongside RLS)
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
    if new.user_id is distinct from old.user_id then
      raise exception 'user_id is immutable';
    end if;
  end if;
  new.updated_at = pg_catalog.now();
  return new;
end;
$$;

-- 5. User-defined Categories & Custom Colors (public-ready, zero hardcoded defaults in DB)
create table if not exists public.tempo_categories (
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  id text not null check (id ~ '^[a-z0-9][a-z0-9_-]{0,39}$'),
  label text not null check (char_length(btrim(label)) between 1 and 40 and public.has_visible_text(label)),
  color_hex text not null check (color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  deleted boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (user_id, id)
);

-- 6. User Preferences (wake/sleep bounds, default buffer, default timezone)
create table if not exists public.tempo_preferences (
  user_id uuid primary key references auth.users(id) on delete cascade default auth.uid(),
  tz text not null default 'UTC' check (char_length(btrim(tz)) between 1 and 64 and public.has_visible_text(tz)),
  wake_minute int not null default 420 check (wake_minute between 0 and 1439),   -- 07:00
  sleep_minute int not null default 1380 check (sleep_minute between 1 and 1440), -- 23:00
  buffer_mins int not null default 5 check (buffer_mins between 0 and 120),
  check (sleep_minute > wake_minute),
  updated_at timestamptz not null default now()
);

create or replace function public.handle_category_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' then
    if new.user_id is distinct from old.user_id or new.id is distinct from old.id then
      raise exception 'Category primary key (user_id, id) is immutable';
    end if;
  end if;
  new.updated_at = pg_catalog.now();
  return new;
end;
$$;

create or replace function public.handle_preferences_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.user_id is distinct from old.user_id then
    raise exception 'user_id is immutable';
  end if;
  new.updated_at = pg_catalog.now();
  return new;
end;
$$;

revoke execute on function public.handle_category_updated_at() from public, anon;
revoke execute on function public.handle_preferences_updated_at() from public, anon;
grant execute on function public.handle_category_updated_at() to service_role;
grant execute on function public.handle_preferences_updated_at() to service_role;

drop trigger if exists trg_categories_updated_at on public.tempo_categories;
create trigger trg_categories_updated_at
  before insert or update on public.tempo_categories
  for each row execute function public.handle_category_updated_at();

drop trigger if exists trg_preferences_updated_at on public.tempo_preferences;
create trigger trg_preferences_updated_at
  before insert or update on public.tempo_preferences
  for each row execute function public.handle_preferences_updated_at();

create index if not exists idx_categories_user_active
  on public.tempo_categories(user_id, updated_at desc) where deleted = false;

-- Strict RLS & Grants (no hard DELETE; full service_role grants for tempo-ai)
do $$
declare tbl text;
begin
  foreach tbl in array array['tempo_categories', 'tempo_preferences'] loop
    execute format('revoke all on table public.%I from public, anon, authenticated;', tbl);
    execute format('grant select, insert, update on table public.%I to authenticated, service_role;', tbl);
    execute format('alter table public.%I enable row level security;', tbl);
    execute format('drop policy if exists "owner_select" on public.%I;', tbl);
    execute format('drop policy if exists "owner_insert" on public.%I;', tbl);
    execute format('drop policy if exists "owner_update" on public.%I;', tbl);
    execute format('create policy "owner_select" on public.%I for select to authenticated using ((select auth.uid()) = user_id);', tbl);
    execute format('create policy "owner_insert" on public.%I for insert to authenticated with check ((select auth.uid()) = user_id);', tbl);
    execute format('create policy "owner_update" on public.%I for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);', tbl);
  end loop;
end $$;

-- Consistency grants for 002 trigger functions
do $$
begin
  if exists (select 1 from pg_proc where proname = 'enforce_api_token_quota' and pronamespace = 'public'::regnamespace) then
    grant execute on function public.enforce_api_token_quota() to service_role;
  end if;
  if exists (select 1 from pg_proc where proname = 'protect_api_token_immutability' and pronamespace = 'public'::regnamespace) then
    grant execute on function public.protect_api_token_immutability() to service_role;
  end if;
end $$;

-- Ensure Supabase Realtime broadcasts UPDATE/DELETE with user_id filter on all tables
do $$
declare
  tbl text;
begin
  foreach tbl in array array['tempo_events','tempo_tasks','tempo_focus_logs','tempo_reports','tempo_categories'] loop
    execute format('alter table public.%I replica identity full;', tbl);
    if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = tbl
      ) then
        execute format('alter publication supabase_realtime add table public.%I;', tbl);
      end if;
    end if;
  end loop;
end $$;
