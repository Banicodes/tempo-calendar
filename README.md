# Tempo Calendar v4 (Flutter — Android, Linux & GitHub Pages)

Native Flutter app with **instant WebSocket realtime sync (<300ms)**, **sign in once forever (OAuth PKCE)**, **strict Row-Level Security (zero anon access)**, **native Android & Linux notifications**, **programmable reports**, and a built-in **GitHub Pages landing site (`docs/index.html`)**.

## 1. One-Time Backend Setup (Supabase, Free Tier)
1. Create a free project at https://supabase.com.
2. Open **SQL Editor** and run `supabase/migrations/001_secure_rls_schema.sql`.
3. Under **Authentication -> Providers**, enable **Google** (and Email/Password).
4. Under **Authentication -> URL Configuration**, add redirect URL: `app.tempo.calendar://login-callback`.

## 2. Publish Repo, Builds & Website on GitHub (Zero Local SDK Needed)
1. Replace `YOUR_GITHUB_USER` in `docs/index.html` and `aur/PKGBUILD` with your GitHub username.
2. Push this repo to GitHub (`main` branch).
3. In **Settings -> Secrets and variables -> Actions**, add two secrets:
   - `SUPABASE_URL`
   - `SUPABASE_ANON_KEY`
4. In **Settings -> Pages**, set Source to **Deploy from a branch -> `main` -> `/docs`**. Your website goes live at `https://<YOUR_GITHUB_USER>.github.io/tempo-calendar/`.
5. Tag and push a release:
   ```bash
   git tag v4.0.0 && git push origin v4.0.0
   ```
   GitHub Actions automatically builds and publishes **tempo-android.apk** and **tempo-linux-x86_64.tar.gz** to your GitHub Release.

## 3. Publish to Arch AUR (`yay -S tempo-calendar-bin`)
```bash
git clone ssh://aur@aur.archlinux.org/tempo-calendar-bin.git ../aur-tempo
cp aur/PKGBUILD ../aur-tempo/ && cd ../aur-tempo
updpkgsums && makepkg --printsrcinfo > .SRCINFO
git add PKGBUILD .SRCINFO && git commit -m "tempo-calendar-bin 4.0.0"
git push -u origin master
```
