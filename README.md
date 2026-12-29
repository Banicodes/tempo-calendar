# Tempo Calendar (v4.0.8)

Native Flutter calendar, recurring tasks, Pomodoro focus studio, and programmable reports for **Android** and **Linux (Arch / CachyOS)** — backed by Supabase Postgres RLS, Realtime WebSocket sync, and optional scoped AI assistant tokens.

## Highlights in v4.0.8
- **Zero-Loss Queue-First Sync:** Writes persist to the local outbox before network send, clear strictly by unique `opId`, use LWW + tombstone conflict checks on flush, paginate past PostgREST's 1,000-row cap, and warn before signing out with unsynced changes.
- **Seamless Offline Mode:** Local offline data survives sign-out, migrates automatically into your account when you sign in, and Settings includes a direct **Sign In to Sync** button.
- **Real Recurrence & Multi-Day Events:** Daily/weekly tasks auto-reset with anti-streak-farming protection; daily/weekly events expand in reports and 30-day reminders; event editing supports full start/end date+time pickers and preserves custom categories/durations.
- **Persisted Pomodoro & Instant Startup:** Non-blocking local startup (`runApp()` immediately), persisted Pomodoro timer with scheduled Android end notifications, and honest `Live` / `Reconnecting` / `Offline` sync status.
- **Scoped & Expiring AI Tokens:** Configurable `read`/`write`/`delete` scopes, expiration dates, individual revocation, 20-token quota, and 60 req/min per-token rate limiting on the `tempo-ai` Edge Function.

## Install

### Arch / CachyOS (checksum-verified `PKGBUILD`)
```bash
mkdir -p /tmp/tempo-pkg && cd /tmp/tempo-pkg && curl -fsSLO https://github.com/Banicodes/tempo-calendar/releases/latest/download/PKGBUILD && makepkg -si
```

### Android
Download `tempo-android.apk` from the [latest GitHub Release](https://github.com/Banicodes/tempo-calendar/releases/latest) (or track this repository in **Obtainium**).

## Development & Release Checklist

1. **Generate platform folders & lock dependencies locally (recommended):**
   ```bash
   flutter create --platforms=linux,android --org app.tempo --project-name tempo_calendar .
   flutter pub get && git add pubspec.lock
   ```
2. **Run unit tests:**
   ```bash
   flutter test
   ```
3. **Database migrations & Edge Function:**
   Apply `supabase/migrations/001_secure_rls_schema.sql` and `supabase/migrations/002_ai_api_tokens.sql` in the Supabase SQL Editor, then deploy the Edge Function:
   ```bash
   npx supabase functions deploy tempo-ai --no-verify-jwt --use-api --project-ref <YOUR_PROJECT_REF>
   ```
4. **Required GitHub Actions Secrets for tagged `v*` releases:**
   - `SUPABASE_URL`, `SUPABASE_ANON_KEY`
   - `ANDROID_KEYSTORE_B64`, `ANDROID_KEYSTORE_PASS`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASS` (required on `v*` tags so releases are always consistently release-signed)

## License
MIT — see [LICENSE](LICENSE).
