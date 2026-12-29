// Tempo Calendar v4.0.5 — Personal AI Assistant Edge Function
// Deploy: npx supabase functions deploy tempo-ai --no-verify-jwt --use-api --project-ref <YOUR_PROJECT_REF>
// Authenticates callers strictly via personal SHA-256 hashed Bearer token with scopes, expiry, and per-token rate limiting.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const ALLOWED_ORIGIN = (Deno.env.get("ALLOWED_ORIGIN") ?? "").trim();

if (!SUPABASE_URL || !SERVICE_ROLE) {
  throw new Error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY");
}

const admin = createClient(SUPABASE_URL, SERVICE_ROLE, {
  auth: { autoRefreshToken: false, persistSession: false },
});

const MAX_BODY_BYTES = 64 * 1024;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQ = 60;
const MAX_EVENT_DURATION_MS = 366 * 86_400_000;
const MIN_YEAR = 1970;
const MAX_YEAR = 2100;
const rateBuckets = new Map<string, number[]>();

const VALID_PRIORITIES = new Set(["P1", "P2", "P3", "P4"]);
const VALID_RECURRENCES = new Set(["none", "daily", "weekly"]);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ISO_TS_RE =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?(Z|([+-])(\d{2}):(\d{2}))$/;
const ISO_DATE_RE = /^(\d{4})-(\d{2})-(\d{2})$/;
const INVISIBLE_RE = /[\u0000-\u001F\u007F\u00A0\u200B-\u200F\u2028-\u202F\u2060\u2800\u3164\uFEFF\s]+/g;

function codePointLength(s: string): number {
  return Array.from(s).length;
}

function hasVisibleText(s: string): boolean {
  return s.replace(INVISIBLE_RE, "").length > 0;
}

function isValidIanaTz(tz: string): boolean {
  if (!tz || tz.includes("\u0000") || codePointLength(tz) > 64) return false;
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

function corsHeaders(): Record<string, string> {
  const h: Record<string, string> = {
    "Access-Control-Allow-Headers": "authorization, content-type",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  };
  if (ALLOWED_ORIGIN && ALLOWED_ORIGIN !== "*") {
    h["Access-Control-Allow-Origin"] = ALLOWED_ORIGIN;
    h["Vary"] = "Origin";
  }
  return h;
}

function json(data: unknown, status = 200, extraHeaders?: Record<string, string>) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...corsHeaders(),
      ...(extraHeaders ?? {}),
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

function parseStrictIsoTs(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  if (raw.includes("\u0000")) return null;
  const s = raw.trim();
  const m = ISO_TS_RE.exec(s);
  if (!m) return null;

  const year = Number(m[1]);
  const month = Number(m[2]);
  const day = Number(m[3]);
  const hour = Number(m[4]);
  const minute = Number(m[5]);
  const second = Number(m[6]);
  if (
    year < MIN_YEAR ||
    year > MAX_YEAR ||
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > 31 ||
    hour > 23 ||
    minute > 59 ||
    second > 59
  ) {
    return null;
  }

  // Validate timezone offset within real IANA range (-12:00 to +14:00)
  if (m[8] !== "Z") {
    const sign = m[9] === "-" ? -1 : 1;
    const offH = Number(m[10]);
    const offM = Number(m[11]);
    if (offM > 59) return null;
    const totalOffsetMins = sign * (offH * 60 + offM);
    if (totalOffsetMins < -12 * 60 || totalOffsetMins > 14 * 60) return null;
  }

  const checkDate = new Date(Date.UTC(year, month - 1, day));
  if (
    checkDate.getUTCFullYear() !== year ||
    checkDate.getUTCMonth() + 1 !== month ||
    checkDate.getUTCDate() !== day
  ) {
    return null;
  }

  const ms = Date.parse(s);
  if (Number.isNaN(ms)) return null;
  const d = new Date(ms);
  const utcYear = d.getUTCFullYear();
  if (utcYear < MIN_YEAR || utcYear > MAX_YEAR) return null;
  return d.toISOString();
}

function parseStrictDate(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  if (raw.includes("\u0000")) return null;
  const s = raw.trim();
  const m = ISO_DATE_RE.exec(s);
  if (!m) return null;
  const year = Number(m[1]);
  const month = Number(m[2]);
  const day = Number(m[3]);
  if (year < MIN_YEAR || year > MAX_YEAR || month < 1 || month > 12 || day < 1 || day > 31) {
    return null;
  }
  const d = new Date(Date.UTC(year, month - 1, day));
  if (d.getUTCFullYear() !== year || d.getUTCMonth() + 1 !== month || d.getUTCDate() !== day) {
    return null;
  }
  return s;
}

function localDateInTz(tzName: string): string | null {
  if (!isValidIanaTz(tzName)) return null;
  try {
    const parts = new Intl.DateTimeFormat("en-CA", {
      timeZone: tzName,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    }).formatToParts(new Date());
    const y = parts.find((p) => p.type === "year")?.value;
    const mo = parts.find((p) => p.type === "month")?.value;
    const da = parts.find((p) => p.type === "day")?.value;
    if (!y || !mo || !da) return null;
    return parseStrictDate(`${y}-${mo}-${da}`);
  } catch {
    return null;
  }
}

function checkRateLimit(tokenId: string): boolean {
  const now = Date.now();
  const cutoff = now - RATE_LIMIT_WINDOW_MS;
  const list = rateBuckets.get(tokenId) ?? [];
  const recent = list.filter((ts) => ts > cutoff);
  if (recent.length >= RATE_LIMIT_MAX_REQ) {
    rateBuckets.set(tokenId, recent);
    return false;
  }
  recent.push(now);
  rateBuckets.set(tokenId, recent);
  if (rateBuckets.size > 2000) {
    for (const [k, v] of rateBuckets) {
      if (v.length === 0 || v[v.length - 1] <= cutoff) rateBuckets.delete(k);
    }
  }
  return true;
}

async function sha256Hex(input: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(input));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function asTrimmedString(
  raw: unknown,
  maxCodePoints: number,
  fallback = "",
  requireVisible = false,
): string | null {
  if (raw === undefined || raw === null) {
    if (requireVisible && !hasVisibleText(fallback)) return null;
    return fallback;
  }
  if (typeof raw !== "string") return null;
  if (raw.includes("\u0000")) return null;
  const s = raw.trim();
  if (codePointLength(s) > maxCodePoints) return null;
  if (requireVisible && !hasVisibleText(s)) return null;
  return s;
}

function asIntInRange(raw: unknown, min: number, max: number, fallback: number): number | null {
  if (raw === undefined || raw === null) return fallback;
  if (typeof raw !== "number" || !Number.isInteger(raw)) return null;
  if (raw < min || raw > max) return null;
  return raw;
}

async function readBodyWithLimit(req: Request, maxBytes: number): Promise<Uint8Array | "too_large"> {
  if (!req.body) return new Uint8Array(0);
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => {});
        return "too_large";
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    out.set(c, offset);
    offset += c.byteLength;
  }
  return out;
}

function parseJsonBody(bytes: Uint8Array): Record<string, unknown> | null {
  try {
    const text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return null;
    return parsed as Record<string, unknown>;
  } catch {
    return null;
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders() });
  }
  if (req.method !== "GET" && req.method !== "POST") {
    return json({ error: "Method not allowed" }, 405);
  }

  const auth = req.headers.get("authorization") ?? "";
  const rawToken = auth.toLowerCase().startsWith("bearer ") ? auth.slice(7).trim() : "";
  if (rawToken.length < 20 || rawToken.length > 256 || rawToken.includes("\u0000")) {
    return json({ error: "Missing or invalid Bearer token" }, 401);
  }

  try {
    const hash = await sha256Hex(rawToken);
    const { data: tok, error: tokErr } = await admin
      .from("tempo_api_tokens")
      .select("id, user_id, scopes, expires_at")
      .eq("token_hash", hash)
      .eq("revoked", false)
      .maybeSingle();

    if (tokErr) {
      console.error("token lookup error", tokErr);
      return json({ error: "Authentication service error" }, 500);
    }
    if (!tok) {
      return json({ error: "Invalid or revoked token" }, 401);
    }
    const expMs = tok.expires_at ? Date.parse(tok.expires_at as string) : NaN;
    if (tok.expires_at && (Number.isNaN(expMs) || expMs <= Date.now())) {
      return json({ error: "Token expired" }, 401);
    }

    const tokenId = tok.id as string;
    if (!checkRateLimit(tokenId)) {
      return json({ error: "Rate limit exceeded" }, 429, { "Retry-After": "60" });
    }

    const userId = tok.user_id as string;
    const scopes = new Set<string>(Array.isArray(tok.scopes) ? (tok.scopes as string[]) : []);
    const nowIso = new Date().toISOString();

    const { data: touched, error: touchErr } = await admin
      .from("tempo_api_tokens")
      .update({ last_used_at: nowIso })
      .eq("id", tokenId)
      .eq("user_id", userId)
      .eq("revoked", false)
      .gt("expires_at", nowIso)
      .select("id")
      .maybeSingle();
    if (touchErr) {
      console.error("last_used_at update failed", touchErr);
      return json({ error: "Authentication service error" }, 500);
    }
    if (!touched) {
      return json({ error: "Invalid or revoked token" }, 401);
    }

    if (req.method === "GET") {
      if (!scopes.has("read")) {
        return json({ error: "Token lacks 'read' scope" }, 403);
      }
      const url = new URL(req.url);
      const rawLimit = Number(url.searchParams.get("limit") ?? "100");
      const limit = Number.isInteger(rawLimit) ? Math.min(Math.max(rawLimit, 1), 200) : 100;
      const rawOffset = Number(url.searchParams.get("offset") ?? "0");
      const offset = Number.isInteger(rawOffset) ? Math.min(Math.max(rawOffset, 0), 10000) : 0;
      const fromParam = url.searchParams.get("from");

      let evQuery = admin
        .from("tempo_events")
        .select("*")
        .eq("user_id", userId)
        .eq("deleted", false);

      if (fromParam === "all") {
        evQuery = evQuery.order("start_at", { ascending: false }).order("id", { ascending: true });
      } else if (fromParam !== null) {
        if (!fromParam.trim()) {
          return json({ error: "Invalid 'from' ISO-8601 timestamp" }, 400);
        }
        const parsedFrom = parseStrictIsoTs(fromParam);
        if (!parsedFrom) {
          return json({ error: "Invalid 'from' ISO-8601 timestamp" }, 400);
        }
        evQuery = evQuery
          .gte("end_at", parsedFrom)
          .order("start_at", { ascending: true })
          .order("id", { ascending: true });
      } else {
        const defaultFrom = new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString();
        evQuery = evQuery
          .gte("end_at", defaultFrom)
          .order("start_at", { ascending: true })
          .order("id", { ascending: true });
      }

      const [ev, tk, fl] = await Promise.all([
        evQuery.range(offset, offset + limit - 1),
        admin
          .from("tempo_tasks")
          .select("*")
          .eq("user_id", userId)
          .eq("deleted", false)
          .order("updated_at", { ascending: false })
          .order("id", { ascending: true })
          .range(offset, offset + limit - 1),
        admin
          .from("tempo_focus_logs")
          .select("*")
          .eq("user_id", userId)
          .eq("deleted", false)
          .order("logged_date", { ascending: false })
          .order("id", { ascending: true })
          .range(offset, offset + limit - 1),
      ]);

      if (ev.error || tk.error || fl.error) {
        console.error("read error", ev.error, tk.error, fl.error);
        return json({ error: "Failed to load user data" }, 500);
      }

      return json({
        events: ev.data ?? [],
        tasks: tk.data ?? [],
        focus_logs: fl.data ?? [],
        pagination: { limit, offset },
      });
    }

    const cl = Number(req.headers.get("content-length") ?? "0");
    if (Number.isFinite(cl) && cl > MAX_BODY_BYTES) {
      return json({ error: "Request body too large" }, 413);
    }

    const rawBytes = await readBodyWithLimit(req, MAX_BODY_BYTES);
    if (rawBytes === "too_large") {
      return json({ error: "Request body too large" }, 413);
    }

    const body = parseJsonBody(rawBytes);
    if (!body) {
      return json({ error: "Invalid JSON body" }, 400);
    }

    const action = typeof body.action === "string" ? body.action : "";

    if (action === "add_event") {
      if (!scopes.has("write")) return json({ error: "Token lacks 'write' scope" }, 403);
      const title = asTrimmedString(body.title, 300, "", true);
      const startAt = parseStrictIsoTs(body.start_at);
      const endAt = parseStrictIsoTs(body.end_at);
      const tzRaw = body.tz === undefined || body.tz === null ? "UTC" : asTrimmedString(body.tz, 64, "", true);
      const category = asTrimmedString(body.category, 40, "focus", true);
      const location = asTrimmedString(body.location, 200, "", false);
      const notes = asTrimmedString(body.notes, 4000, "", false);
      const recurrence = body.recurrence === undefined || body.recurrence === null
        ? "none"
        : asTrimmedString(body.recurrence, 40, "", true);

      if (!title) return json({ error: "title is required (1..300 visible chars)" }, 400);
      if (!startAt || !endAt) return json({ error: "start_at and end_at must be valid ISO-8601 timestamps (1970..2100)" }, 400);
      const startMs = Date.parse(startAt);
      const endMs = Date.parse(endAt);
      if (endMs < startMs) return json({ error: "end_at must be >= start_at" }, 400);
      if (endMs - startMs > MAX_EVENT_DURATION_MS) {
        return json({ error: "Event duration cannot exceed 366 days" }, 400);
      }
      if (!tzRaw || !isValidIanaTz(tzRaw)) return json({ error: "Invalid IANA timezone (tz)" }, 400);
      if (!recurrence || !VALID_RECURRENCES.has(recurrence)) {
        return json({ error: "recurrence must be none, daily, or weekly" }, 400);
      }
      if (category === null || location === null || notes === null) {
        return json({ error: "Invalid event fields" }, 400);
      }

      const { data, error } = await admin
        .from("tempo_events")
        .insert({
          user_id: userId,
          title,
          start_at: startAt,
          end_at: endAt,
          tz: tzRaw,
          category,
          location,
          notes,
          recurrence,
        })
        .select()
        .single();
      if (error) {
        console.error("add_event error", error);
        return json({ error: "Failed to create event" }, 500);
      }
      return json({ event: data }, 201);
    }

    if (action === "add_task") {
      if (!scopes.has("write")) return json({ error: "Token lacks 'write' scope" }, 403);
      const title = asTrimmedString(body.title, 300, "", true);
      const durationMins = asIntInRange(body.duration_mins, 1, 1440, 30);
      const category = asTrimmedString(body.category, 40, "focus", true);
      const priority = body.priority === undefined ? "P2" : body.priority;
      const recurrence = body.recurrence === undefined || body.recurrence === null
        ? "none"
        : asTrimmedString(body.recurrence, 40, "", true);

      if (!title) return json({ error: "title is required (1..300 visible chars)" }, 400);
      if (durationMins === null) return json({ error: "duration_mins must be integer 1..1440" }, 400);
      if (typeof priority !== "string" || !VALID_PRIORITIES.has(priority)) {
        return json({ error: "priority must be P1, P2, P3, or P4" }, 400);
      }
      if (!recurrence || !VALID_RECURRENCES.has(recurrence)) {
        return json({ error: "recurrence must be none, daily, or weekly" }, 400);
      }
      if (category === null) return json({ error: "Invalid category" }, 400);

      const { data, error } = await admin
        .from("tempo_tasks")
        .insert({
          user_id: userId,
          title,
          duration_mins: durationMins,
          category,
          priority,
          recurrence,
        })
        .select()
        .single();
      if (error) {
        console.error("add_task error", error);
        return json({ error: "Failed to create task" }, 500);
      }
      return json({ task: data }, 201);
    }

    if (action === "update_task") {
      if (!scopes.has("write")) return json({ error: "Token lacks 'write' scope" }, 403);
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return json({ error: "Valid task id (UUID) is required" }, 400);
      }

      const patch: Record<string, unknown> = {};

      if (Object.prototype.hasOwnProperty.call(body, "title") && body.title !== undefined) {
        const title = asTrimmedString(body.title, 300, "", true);
        if (!title) return json({ error: "title must be 1..300 visible chars" }, 400);
        patch.title = title;
      }
      if (Object.prototype.hasOwnProperty.call(body, "duration_mins") && body.duration_mins !== undefined) {
        if (
          typeof body.duration_mins !== "number" ||
          !Number.isInteger(body.duration_mins) ||
          body.duration_mins < 1 ||
          body.duration_mins > 1440
        ) {
          return json({ error: "duration_mins must be integer 1..1440" }, 400);
        }
        patch.duration_mins = body.duration_mins;
      }
      if (Object.prototype.hasOwnProperty.call(body, "category") && body.category !== undefined) {
        const category = asTrimmedString(body.category, 40, "", true);
        if (!category) return json({ error: "category must be 1..40 visible chars" }, 400);
        patch.category = category;
      }
      if (Object.prototype.hasOwnProperty.call(body, "priority") && body.priority !== undefined) {
        if (typeof body.priority !== "string" || !VALID_PRIORITIES.has(body.priority)) {
          return json({ error: "priority must be P1, P2, P3, or P4" }, 400);
        }
        patch.priority = body.priority;
      }
      if (Object.prototype.hasOwnProperty.call(body, "recurrence") && body.recurrence !== undefined) {
        const recurrence = asTrimmedString(body.recurrence, 40, "", true);
        if (!recurrence || !VALID_RECURRENCES.has(recurrence)) {
          return json({ error: "recurrence must be none, daily, or weekly" }, 400);
        }
        patch.recurrence = recurrence;
      }
      if (Object.prototype.hasOwnProperty.call(body, "mit") && body.mit !== undefined) {
        if (typeof body.mit !== "boolean") {
          return json({ error: "mit must be boolean" }, 400);
        }
        patch.mit = body.mit;
      }
      if (Object.prototype.hasOwnProperty.call(body, "done") && body.done !== undefined) {
        if (typeof body.done !== "boolean") {
          return json({ error: "done must be boolean" }, 400);
        }
        patch.done = body.done;
      }

      if (Object.keys(patch).length === 0) {
        return json(
          { error: "At least one updatable field is required (title, duration_mins, category, priority, recurrence, mit, done)" },
          400,
        );
      }

      const { data, error } = await admin
        .from("tempo_tasks")
        .update(patch)
        .eq("id", body.id)
        .eq("user_id", userId)
        .eq("deleted", false)
        .select()
        .maybeSingle();
      if (error) {
        console.error("update_task error", error);
        return json({ error: "Failed to update task" }, 500);
      }
      if (!data) return json({ error: "Task not found" }, 404);
      return json({ task: data });
    }

    if (action === "toggle_task") {
      if (!scopes.has("write")) return json({ error: "Token lacks 'write' scope" }, 403);
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return json({ error: "Valid task id (UUID) is required" }, 400);
      }
      if (typeof body.done !== "boolean") {
        return json({ error: "done must be boolean" }, 400);
      }
      const { data, error } = await admin
        .from("tempo_tasks")
        .update({ done: body.done })
        .eq("id", body.id)
        .eq("user_id", userId)
        .eq("deleted", false)
        .select()
        .maybeSingle();
      if (error) {
        console.error("toggle_task error", error);
        return json({ error: "Failed to update task" }, 500);
      }
      if (!data) return json({ error: "Task not found" }, 404);
      return json({ task: data });
    }

    if (action === "delete_task") {
      if (!scopes.has("delete")) return json({ error: "Token lacks 'delete' scope" }, 403);
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return json({ error: "Valid task id (UUID) is required" }, 400);
      }
      const { data, error } = await admin
        .from("tempo_tasks")
        .update({ deleted: true })
        .eq("id", body.id)
        .eq("user_id", userId)
        .eq("deleted", false)
        .select("id")
        .maybeSingle();
      if (error) {
        console.error("delete_task error", error);
        return json({ error: "Failed to delete task" }, 500);
      }
      if (!data) return json({ error: "Task not found" }, 404);
      return json({ deleted_id: data.id });
    }

    if (action === "delete_event") {
      if (!scopes.has("delete")) return json({ error: "Token lacks 'delete' scope" }, 403);
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return json({ error: "Valid event id (UUID) is required" }, 400);
      }
      const { data, error } = await admin
        .from("tempo_events")
        .update({ deleted: true })
        .eq("id", body.id)
        .eq("user_id", userId)
        .eq("deleted", false)
        .select("id")
        .maybeSingle();
      if (error) {
        console.error("delete_event error", error);
        return json({ error: "Failed to delete event" }, 500);
      }
      if (!data) return json({ error: "Event not found" }, 404);
      return json({ deleted_id: data.id });
    }

    if (action === "log_focus") {
      if (!scopes.has("write")) return json({ error: "Token lacks 'write' scope" }, 403);
      const title = asTrimmedString(body.title, 300, "Deep Focus", true);
      const minutes = asIntInRange(body.minutes, 1, 1440, 25);
      const category = asTrimmedString(body.category, 40, "focus", true);
      const mode = asTrimmedString(body.mode, 40, "pomodoro", true);
      const pomodoros = asIntInRange(body.pomodoros, 0, 1000, 1);

      let validatedTz: string | null = null;
      if (body.tz !== undefined && body.tz !== null) {
        const tzStr = asTrimmedString(body.tz, 64, "", true);
        if (!tzStr || !isValidIanaTz(tzStr)) {
          return json({ error: "Invalid IANA timezone (tz)" }, 400);
        }
        validatedTz = tzStr;
      }

      let loggedDate: string | null = null;
      if (body.logged_date !== undefined && body.logged_date !== null) {
        loggedDate = parseStrictDate(body.logged_date);
        if (!loggedDate) {
          return json({ error: "logged_date must be a valid YYYY-MM-DD date (1970..2100)" }, 400);
        }
      } else if (validatedTz) {
        loggedDate = localDateInTz(validatedTz);
        if (!loggedDate) return json({ error: "Invalid IANA timezone (tz)" }, 400);
      }

      if (!title || minutes === null || pomodoros === null || category === null || mode === null) {
        return json({ error: "Invalid focus log fields" }, 400);
      }

      const row: Record<string, unknown> = {
        user_id: userId,
        title,
        minutes,
        category,
        mode,
        pomodoros,
      };
      if (loggedDate) row.logged_date = loggedDate;

      const { data, error } = await admin
        .from("tempo_focus_logs")
        .insert(row)
        .select()
        .single();
      if (error) {
        console.error("log_focus error", error);
        return json({ error: "Failed to log focus session" }, 500);
      }
      return json({ focus_log: data }, 201);
    }

    return json(
      { error: "Unknown action. Supported: add_event, add_task, update_task, toggle_task, delete_task, delete_event, log_focus" },
      400,
    );
  } catch (e) {
    console.error("tempo-ai unhandled error", e);
    return json({ error: "Internal server error" }, 500);
  }
});
