-- Tempo Calendar v4.0.2 — Personal Revocable AI Assistant Tokens
-- Plaintext tokens are NEVER stored; only 64-char hex SHA-256 hashes are stored.

create table if not exists public.tempo_api_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  label text not null default 'Gemini Chat' check (char_length(label) between 1 and 80),
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  revoked boolean not null default false,
  last_used_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists idx_api_tokens_user on public.tempo_api_tokens(user_id);

create or replace function public.protect_api_token_immutability()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.revoked = true and new.revoked = false then
    raise exception 'Revoked API tokens cannot be reactivated';
  end if;
  if new.id is distinct from old.id or new.user_id is distinct from old.user_id or new.token_hash is distinct from old.token_hash or new.created_at is distinct from old.created_at then
    raise exception 'Immutable token fields cannot be modified';
  end if;
  return new;
end;
$$;

revoke execute on function public.protect_api_token_immutability() from public, anon;

drop trigger if exists trg_protect_api_tokens on public.tempo_api_tokens;
create trigger trg_protect_api_tokens
  before update on public.tempo_api_tokens
  for each row execute function public.protect_api_token_immutability();

revoke all on table public.tempo_api_tokens from public, anon, authenticated;
grant select (id, user_id, label, revoked, last_used_at, created_at) on table public.tempo_api_tokens to authenticated;
grant insert (user_id, label, token_hash) on table public.tempo_api_tokens to authenticated;
grant update (label, revoked) on table public.tempo_api_tokens to authenticated;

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
