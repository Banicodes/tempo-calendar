-- Tempo Calendar v4 — Revocable Personal AI API Tokens
-- Only SHA-256 hashes are stored. Plaintext tokens are shown once at creation and never persisted.

create table if not exists public.tempo_api_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  label text not null default 'Gemini Chat',
  token_hash text not null unique,
  revoked boolean not null default false,
  last_used_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists idx_api_tokens_hash on public.tempo_api_tokens(token_hash) where revoked = false;
create index if not exists idx_api_tokens_user on public.tempo_api_tokens(user_id);

revoke all on table public.tempo_api_tokens from anon;
grant select, insert, update, delete on table public.tempo_api_tokens to authenticated;
alter table public.tempo_api_tokens enable row level security;

drop policy if exists "owner_tokens" on public.tempo_api_tokens;
create policy "owner_tokens" on public.tempo_api_tokens
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);
