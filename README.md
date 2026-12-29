# Tempo Calendar v4.0.2 (Native Flutter · Android & Linux)

Secure, local-first calendar, recurring tasks, Pomodoro focus studio, and programmable reports with instant Supabase Realtime sync and OS-secured OAuth PKCE sessions.

## 1. Supabase Setup (Free Tier)
1. Create a free Supabase project.
2. In **SQL Editor**, run:
   - `supabase/migrations/001_secure_rls_schema.sql`
   - `supabase/migrations/002_ai_api_tokens.sql`
3. In **Authentication -> Providers**, enable **Email** and **Google** (paste your Google Cloud OAuth Web Client ID & Secret; set Google's Authorized Redirect URI to `https://<your-ref>.supabase.co/auth/v1/callback`).
4. In **Authentication -> URL Configuration**:
   - Set **Site URL** to `https://banicodes.github.io/tempo-calendar/`
   - Add **Redirect URLs**:
     - `app.tempo.calendar://**` (Android deep-link)
     - `http://127.0.0.1:43821/callback` (Linux desktop loopback)
5. Optional AI Assistant Edge Function:
   ```sh
   npx supabase login
   npx supabase link --project-ref <your-ref>
   npx supabase functions deploy tempo-ai --no-verify-jwt --use-api
   ```

## 2. GitHub Pages & Automated Builds
1. Push this repo to `https://github.com/Banicodes/tempo-calendar`.
2. In **Settings -> Secrets and variables -> Actions**, add:
   - `SUPABASE_URL` (e.g. `https://<ref>.supabase.co`)
   - `SUPABASE_ANON_KEY` (your publishable anon key — never `service_role`)
   - Optional (recommended for Obtainium upgrades): `ANDROID_KEYSTORE_B64`, `ANDROID_KEYSTORE_PASS`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASS`
3. In **Settings -> Pages**, set Source to **Deploy from a branch -> `main` -> `/docs`**. Live at `https://banicodes.github.io/tempo-calendar/`.
4. Tag a release to compile both `tempo-android.apk` and `tempo-linux-x86_64.tar.gz` (CI pins Java 17 for Android Gradle):
   ```sh
   git tag v4.0.2 && git push origin v4.0.2
   ```

## 3. Arch / CachyOS Installation
Direct pacman install from `aur/PKGBUILD`:
```sh
mkdir -p /tmp/tempo-pkg && cd /tmp/tempo-pkg && curl -sLO https://raw.githubusercontent.com/Banicodes/tempo-calendar/main/aur/PKGBUILD && makepkg -si
```
*(When Arch reopens new AUR account registrations, run `updpkgsums && makepkg --printsrcinfo > .SRCINFO` in `aur/` and push to `ssh://aur@aur.archlinux.org/tempo-calendar-bin.git`.)*
