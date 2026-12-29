-- Tempo Calendar v4.0.5 — Scoped, Expiring, Individually Revocable AI Assistant API Tokens
-- Stores ONLY 64-char SHA-256 hex hashes of personal tokens; raw tokens are never stored.
-- Enforces max 20 active (non-revoked, unexpired) tokens per user via advisory-locked trigger.

create table if not exists public.tempo_api_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  label text not null default 'Gemini Chat' check (char_length(btrim(label)) between 1 and 80),
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  scopes text[] not null default array['read', 'write']::text[] check (
    cardinality(scopes) between 1 and 3
    and scopes <@ array['read', 'write', 'delete']::text[]
  ),
  expires_at timestamptz not null default (now() + interval '90 days'),
  revoked boolean not null default false,
  last_used_at timestamptz,
  created_at timestamptz not null default now()
);

-- Idempotent upgrade columns for existing v4.0.x deployments
alter table public.tempo_api_tokens add column if not exists scopes text[] not null default array['read', 'write']::text[];
alter table public.tempo_api_tokens add column if not exists expires_at timestamptz not null default (now() + interval '90 days');

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'chk_api_tokens_scopes' and conrelid = 'public.tempo_api_tokens'::regclass
  ) then
    alter table public.tempo_api_tokens
      add constraint chk_api_tokens_scopes
      check (cardinality(scopes) between 1 and 3 and scopes <@ array['read', 'write', 'delete']::text[]) not valid;
  end if;
end $$;

create index if not exists idx_api_tokens_user on public.tempo_api_tokens(user_id);
create index if not exists idx_api_tokens_user_active on public.tempo_api_tokens(user_id) where revoked = false;

create or replace function public.enforce_api_token_quota()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  active_count int;
begin
  -- Serialize concurrent token creations for the same user so quota cannot race past 20
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.user_id::text, 0));

  select count(*) into active_count
  from public.tempo_api_tokens
  where user_id = new.user_id
    and revoked = false
    and expires_at > pg_catalog.now();

  if active_count >= 20 then
    raise exception 'Maximum of 20 active AI tokens reached. Revoke an unused token first.';
  end if;
  if not pg_catalog.isfinite(new.expires_at)
     or new.expires_at <= pg_catalog.now()
     or new.expires_at > pg_catalog.now() + interval '366 days' then
    raise exception 'Token expiry must be finite and within 366 days from now.';
  end if;
  return new;
end;
$$;

revoke execute on function public.enforce_api_token_quota() from public, anon;

drop trigger if exists trg_api_tokens_quota on public.tempo_api_tokens;
create trigger trg_api_tokens_quota
before insert on public.tempo_api_tokens
for each row execute function public.enforce_api_token_quota();

create or replace function public.protect_api_token_immutability()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.revoked = true and new.revoked = false then
    raise exception 'Revoked tokens cannot be reactivated';
  end if;
  if new.id is distinct from old.id
     or new.user_id is distinct from old.user_id
     or new.token_hash is distinct from old.token_hash
     or new.scopes is distinct from old.scopes
     or new.expires_at is distinct from old.expires_at
     or new.created_at is distinct from old.created_at then
    raise exception 'Immutable token fields cannot be modified';
  end if;
  return new;
end;
$$;

revoke execute on function public.protect_api_token_immutability() from public, anon;

drop trigger if exists trg_api_tokens_immutable on public.tempo_api_tokens;
create trigger trg_api_tokens_immutable
before update on public.tempo_api_tokens
for each row execute function public.protect_api_token_immutability();

revoke all on table public.tempo_api_tokens from public, anon, authenticated;
grant select (id, user_id, label, scopes, expires_at, revoked, last_used_at, created_at) on table public.tempo_api_tokens to authenticated;
grant insert (user_id, label, token_hash, scopes, expires_at) on table public.tempo_api_tokens to authenticated;
grant update (label, revoked) on table public.tempo_api_tokens to authenticated;
grant select, insert, update on table public.tempo_api_tokens to service_role;

alter table public.tempo_api_tokens enable row level security;

drop policy if exists "owner_tokens" on public.tempo_api_tokens;
drop policy if exists "owner_tokens_select" on public.tempo_api_tokens;
drop policy if exists "owner_tokens_insert" on public.tempo_api_tokens;
drop policy if exists "owner_tokens_update" on public.tempo_api_tokens;

create policy "owner_tokens_select" on public.tempo_api_tokens
for select to authenticated
using ((select auth.uid()) = user_id);

create policy "owner_tokens_insert" on public.tempo_api_tokens
for insert to authenticated
with check ((select auth.uid()) = user_id);

create policy "owner_tokens_update" on public.tempo_api_tokens
for update to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);
