// Supabase Edge Function: tempo-ai (v4.3.0 — Full CRUD, Custom Colors, Categories, Smart Helpers & Hardened Security)
// Deploy with: supabase functions deploy tempo-ai --no-verify-jwt
// Required Secrets: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY
// Optional Secret: ALLOWED_ORIGIN (comma-separated HTTPS origins, e.g. https://banicodes.github.io)

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const RAW_ALLOWED_ORIGINS = (Deno.env.get("ALLOWED_ORIGIN") || "")
  .split(",")
  .map((s) => s.trim())
  .filter((s) => s.length > 0 && s !== "*");

const MAX_BODY_BYTES = 128 * 1024;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQ = 60;
const LAST_USED_TOUCH_INTERVAL_MS = 60_000;
const rateBuckets = new Map<string, number[]>();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE_RE = /^(\d{4})-(\d{2})-(\d{2})$/;
const HEX_COLOR_RE = /^#[0-9A-Fa-f]{6}$/;
const SLUG_RE = /^[a-z0-9][a-z0-9_-]{0,39}$/;
const RAW_TOKEN_RE = /^[A-Za-z0-9_-]{20,256}$/;
const ISO_TS_RE =
  /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|[+-]\d{2}:\d{2})$/i;
const INVISIBLE_RE =
  /[\x00-\x1F\x7F\u00A0\u00AD\u200B-\u200F\u2028-\u202F\u2060\u2066-\u2069\u2800\u3164\uFEFF\s]+/g;

const VALID_PRIORITIES = new Set(["P1", "P2", "P3", "P4"]);
const VALID_RECURRENCES = new Set(["none", "daily", "weekly", "weekdays", "monthly"]);
const VALID_REMINDER_MODES = new Set(["notification", "alarm"]);
const VALID_FOCUS_MODES = new Set(["pomodoro", "stopwatch", "deep_work", "manual"]);

const EVENT_COLS =
  "id,title,start_at,end_at,tz,category,color_hex,location,notes,recurrence,reminder_mins,reminder_mode,is_all_day,completed,updated_at";
const TASK_COLS =
  "id,title,done,priority,duration_mins,category,recurrence,mit,streak,last_completed_date,notes,created_at,updated_at";
const FOCUS_COLS = "id,title,logged_date,minutes,category,mode,updated_at";
const CATEGORY_COLS = "id,label,color_hex,updated_at";
const REPORT_COLS = "id,title,config,updated_at";
const PREF_COLS = "tz,wake_minute,sleep_minute,buffer_mins,updated_at";

const MIN_TS_MS = Date.UTC(1970, 0, 1, 0, 0, 0);
const MAX_TS_MS = Date.UTC(2100, 0, 1, 0, 0, 0);

export function hasVisibleText(s: string): boolean {
  return s.replace(INVISIBLE_RE, "").length > 0;
}

export function cleanText(v: unknown, maxLen: number): string | null {
  if (typeof v !== "string") return null;
  if (v.includes("\u0000")) return null;
  const trimmed = v.trim();
  const cps = Array.from(trimmed);
  if (cps.length > maxLen) return null;
  return trimmed;
}

export function parseColorHex(v: unknown): { ok: true; value: string | null } | { ok: false } {
  if (v === undefined || v === null || v === "") return { ok: true, value: null };
  if (typeof v !== "string") return { ok: false };
  const s = v.trim();
  if (!HEX_COLOR_RE.test(s)) return { ok: false };
  return { ok: true, value: s.toUpperCase() };
}

export function parseReminderMins(
  v: unknown,
  defaultVal: number | null = 30,
): { ok: true; value: number | null } | { ok: false } {
  if (v === undefined) return { ok: true, value: defaultVal };
  if (v === null || v === "" || v === "off" || v === "none") return { ok: true, value: null };
  const n = parseStrictInt(v, 0, 10080);
  if (n === null) return { ok: false };
  return { ok: true, value: n };
}

export function parseReminderMode(
  v: unknown,
  defaultVal = "notification",
): { ok: true; value: string } | { ok: false } {
  if (v === undefined || v === null || v === "") return { ok: true, value: defaultVal };
  if (typeof v !== "string") return { ok: false };
  const s = v.trim().toLowerCase();
  if (!VALID_REMINDER_MODES.has(s)) return { ok: false };
  return { ok: true, value: s };
}

export function buildHelpPayload() {
  return {
    version: "4.3.0",
    auth: "Authorization: Bearer <YOUR_TEMPO_AI_TOKEN>",
    content_type: "application/json",
    get_snapshot: "GET ?limit=100&offset=0 returns events, tasks, focus_logs, categories, reports, preferences",
    actions: {
      help: { scope: "read", params: {}, description: "Returns this live schema of all supported actions" },
      list_events: { scope: "read", params: { from: "ISO?", to: "ISO?", category: "slug?", limit: "1..200?", offset: "int?" } },
      search_events: { scope: "read", params: { query: "string", limit: "1..100?" } },
      get_event: { scope: "read", params: { id: "uuid" } },
      add_event: {
        scope: "write",
        params: {
          title: "string (required)",
          start_at: "ISO timestamp (required)",
          end_at: "ISO timestamp (required)",
          tz: "IANA timezone (default UTC)",
          category: "slug (default focus)",
          color_hex: "#RRGGBB | null",
          location: "string?",
          notes: "string?",
          recurrence: "none | daily | weekly | weekdays | monthly",
          reminder_mins: "0..10080 | null (default 30)",
          reminder_mode: "notification | alarm (default notification)",
          is_all_day: "boolean (default false)",
          completed: "boolean (default false)",
        },
      },
      bulk_add_events: { scope: "write", params: { events: "array<add_event> (1..50)" } },
      update_event: { scope: "write", params: { id: "uuid", "...": "any add_event field" } },
      reschedule_event: { scope: "write", params: { id: "uuid", start_at: "ISO", end_at: "ISO?" } },
      split_event: { scope: "write", params: { id: "uuid", break_mins: "0..120?", split_at: "ISO?", first_title: "string?", second_title: "string?" } },
      delete_event: { scope: "delete", params: { id: "uuid" } },
      list_tasks: { scope: "read", params: { done: "bool?", priority: "P1..P4?", mit: "bool?", category: "slug?", limit: "int?", offset: "int?" } },
      add_task: { scope: "write", params: { title: "string", priority: "P1..P4?", duration_mins: "5..480?", category: "slug?", recurrence: "none|daily|weekly?", mit: "bool?", notes: "string?" } },
      update_task: { scope: "write", params: { id: "uuid", "...": "any add_task field or done" } },
      toggle_task: { scope: "write", params: { id: "uuid" } },
      delete_task: { scope: "delete", params: { id: "uuid" } },
      list_focus_logs: { scope: "read", params: { from: "YYYY-MM-DD?", to: "YYYY-MM-DD?", category: "slug?", mode: "string?" } },
      log_focus: { scope: "write", params: { title: "string", minutes: "1..720", logged_date: "YYYY-MM-DD?", category: "slug?", mode: "pomodoro|stopwatch|deep_work|manual?" } },
      delete_focus_log: { scope: "delete", params: { id: "uuid" } },
      list_categories: { scope: "read", params: {} },
      upsert_category: { scope: "write", params: { id: "slug", label: "string", color_hex: "#RRGGBB" } },
      delete_category: { scope: "delete", params: { id: "slug" } },
      list_reports: { scope: "read", params: {} },
      create_report: { scope: "write", params: { title: "string", config: "object" } },
      delete_report: { scope: "delete", params: { id: "uuid" } },
      get_preferences: { scope: "read", params: {} },
      update_preferences: { scope: "write", params: { tz: "IANA?", wake_minute: "0..1439?", sleep_minute: "0..1439?", buffer_mins: "0..120?" } },
      find_free_slots: { scope: "read", params: { date: "YYYY-MM-DD", duration_mins: "int?", buffer_mins: "int?", tz: "IANA?" } },
      daily_summary: { scope: "read", params: { date: "YYYY-MM-DD?", tz: "IANA?" } },
      read_all: { scope: "read", params: { days: "1..30 (default 7)", tz: "IANA?", min_free_mins: "15..240 (default 30)", include_done_tasks: "bool?" }, description: "Returns all tasks, upcoming events, free slots per day, categories & preferences in one AI-ready payload" },
      apply_schedule_plan: { scope: "write (and delete if delete_*_ids provided)", params: { add_events: "array<add_event>?", update_events: "array<{id,...}>?", add_tasks: "array<add_task>?", update_tasks: "array<{id,...}>?", delete_event_ids: "array<uuid>?", delete_task_ids: "array<uuid>?" }, description: "Applies an entire AI-generated schedule update in a single request" },
    },
  };
}

export function parseSlug(v: unknown): string | null {
  if (typeof v !== "string") return null;
  const s = v.trim().toLowerCase();
  if (!SLUG_RE.test(s)) return null;
  return s;
}

export function parseStrictInt(v: unknown, min: number, max: number): number | null {
  if (typeof v === "number") {
    if (!Number.isInteger(v) || v < min || v > max) return null;
    return v;
  }
  if (typeof v === "string") {
    if (!/^-?\d+$/.test(v.trim())) return null;
    const n = Number(v.trim());
    if (!Number.isInteger(n) || n < min || n > max) return null;
    return n;
  }
  return null;
}

export function isValidCalendarDate(y: number, m: number, d: number): boolean {
  if (y < 1970 || y > 2100 || m < 1 || m > 12 || d < 1 || d > 31) return false;
  const dt = new Date(Date.UTC(y, m - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === m - 1 && dt.getUTCDate() === d;
}

export function parseDateYmd(v: unknown): string | null {
  if (typeof v !== "string") return null;
  const s = v.trim();
  const match = DATE_RE.exec(s);
  if (!match) return null;
  const y = Number(match[1]);
  const m = Number(match[2]);
  const d = Number(match[3]);
  if (!isValidCalendarDate(y, m, d)) return null;
  return s;
}

export function parseIsoTimestamp(v: unknown): { iso: string; ms: number } | null {
  if (typeof v !== "string") return null;
  const s = v.trim();
  const match = ISO_TS_RE.exec(s);
  if (!match) return null;
  const y = Number(match[1]);
  const mo = Number(match[2]);
  const d = Number(match[3]);
  const h = Number(match[4]);
  const mi = Number(match[5]);
  const sec = match[6] ? Number(match[6]) : 0;
  const fracRaw = match[7] || "";
  const msFrac = fracRaw ? Number(fracRaw.padEnd(3, "0").slice(0, 3)) : 0;
  const tzPart = match[8].toUpperCase();

  if (!isValidCalendarDate(y, mo, d)) return null;
  if (h < 0 || h > 23 || mi < 0 || mi > 59 || sec < 0 || sec > 59) return null;

  let offsetMins = 0;
  if (tzPart !== "Z") {
    const sign = tzPart[0] === "+" ? 1 : -1;
    const oh = Number(tzPart.slice(1, 3));
    const om = Number(tzPart.slice(4, 6));
    if (oh > 14 || om > 59) return null;
    offsetMins = sign * (oh * 60 + om);
  }

  const utcMs = Date.UTC(y, mo - 1, d, h, mi, sec, msFrac) - offsetMins * 60_000;
  if (!Number.isFinite(utcMs) || utcMs < MIN_TS_MS || utcMs > MAX_TS_MS) return null;
  return { iso: new Date(utcMs).toISOString(), ms: utcMs };
}

export function isValidIanaTz(tz: string): boolean {
  if (!tz || tz.length > 64 || !hasVisibleText(tz)) return false;
  try {
    Intl.DateTimeFormat("en-US", { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

export function todayInTz(tz: string): string {
  const safeTz = isValidIanaTz(tz) ? tz : "UTC";
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: safeTz,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date());
  const y = parts.find((p) => p.type === "year")?.value ?? "1970";
  const m = parts.find((p) => p.type === "month")?.value ?? "01";
  const d = parts.find((p) => p.type === "day")?.value ?? "01";
  return `${y}-${m}-${d}`;
}

export function escapeIlike(q: string): string {
  return q.replace(/[%_\\]/g, "\\$&");
}

function buildHeaders(req: Request): Headers {
  const h = new Headers({
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
  });
  const origin = req.headers.get("origin");
  if (origin && RAW_ALLOWED_ORIGINS.includes(origin)) {
    h.set("Access-Control-Allow-Origin", origin);
    h.set("Access-Control-Allow-Headers", "authorization, content-type");
    h.set("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
    h.set("Access-Control-Max-Age", "86400");
    h.set("Vary", "Origin");
  }
  return h;
}

function jsonResp(req: Request, status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: buildHeaders(req) });
}

async function sha256Hex(raw: string): Promise<string> {
  const data = new TextEncoder().encode(raw);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function checkRateLimit(bucketKey: string): boolean {
  const now = Date.now();
  if (rateBuckets.size > 5000) {
    for (const [k, arr] of rateBuckets.entries()) {
      const fresh = arr.filter((t) => now - t < RATE_LIMIT_WINDOW_MS);
      if (fresh.length === 0) rateBuckets.delete(k);
      else rateBuckets.set(k, fresh);
    }
  }
  const existing = (rateBuckets.get(bucketKey) || []).filter((t) => now - t < RATE_LIMIT_WINDOW_MS);
  if (existing.length >= RATE_LIMIT_MAX_REQ) {
    rateBuckets.set(bucketKey, existing);
    return false;
  }
  existing.push(now);
  rateBuckets.set(bucketKey, existing);
  return true;
}

async function readBodyWithLimit(req: Request): Promise<string | null> {
  const clHeader = req.headers.get("content-length");
  if (clHeader !== null) {
    const cl = Number(clHeader);
    if (!Number.isFinite(cl) || cl < 0 || cl > MAX_BODY_BYTES) return null;
  }
  if (!req.body) return "";
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > MAX_BODY_BYTES) {
        await reader.cancel();
        return null;
      }
      chunks.push(value);
    }
  } catch {
    return null;
  }
  const merged = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    merged.set(c, offset);
    offset += c.byteLength;
  }
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(merged);
  } catch {
    return null;
  }
}

export interface FreeSlot {
  start_at: string;
  end_at: string;
  duration_mins: number;
}

export function computeFreeSlotsForRange(params: {
  dayStartUtcMs: number;
  dayEndUtcMs: number;
  busyIntervals: Array<{ startMs: number; endMs: number }>;
  minDurationMins: number;
  bufferMins: number;
  limit: number;
}): FreeSlot[] {
  const { dayStartUtcMs, dayEndUtcMs, busyIntervals, minDurationMins, bufferMins, limit } = params;
  const bufMs = bufferMins * 60_000;
  const minMs = minDurationMins * 60_000;

  // Expand each busy interval by bufferMins and clamp to [dayStartUtcMs, dayEndUtcMs]
  const expanded = busyIntervals
    .map((b) => ({
      start: Math.max(dayStartUtcMs, b.startMs - bufMs),
      end: Math.min(dayEndUtcMs, b.endMs + bufMs),
    }))
    .filter((b) => b.end > b.start)
    .sort((a, b) => a.start - b.start);

  const merged: Array<{ start: number; end: number }> = [];
  for (const b of expanded) {
    if (merged.length === 0 || b.start > merged[merged.length - 1].end) {
      merged.push({ ...b });
    } else if (b.end > merged[merged.length - 1].end) {
      merged[merged.length - 1].end = b.end;
    }
  }

  const slots: FreeSlot[] = [];
  let cursor = dayStartUtcMs;
  for (const b of merged) {
    if (b.start - cursor >= minMs) {
      slots.push({
        start_at: new Date(cursor).toISOString(),
        end_at: new Date(b.start).toISOString(),
        duration_mins: Math.floor((b.start - cursor) / 60_000),
      });
      if (slots.length >= limit) return slots;
    }
    if (b.end > cursor) cursor = b.end;
  }
  if (dayEndUtcMs - cursor >= minMs && slots.length < limit) {
    slots.push({
      start_at: new Date(cursor).toISOString(),
      end_at: new Date(dayEndUtcMs).toISOString(),
      duration_mins: Math.floor((dayEndUtcMs - cursor) / 60_000),
    });
  }
  return slots;
}

async function handleRequest(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: buildHeaders(req) });
  }
  if (req.method !== "GET" && req.method !== "POST") {
    return jsonResp(req, 405, { error: "Method not allowed" });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !serviceKey) {
    return jsonResp(req, 500, { error: "Server misconfiguration" });
  }

  const authHeader = req.headers.get("authorization") || "";
  if (!authHeader.toLowerCase().startsWith("bearer ")) {
    return jsonResp(req, 401, { error: "Missing Bearer token" });
  }
  const rawToken = authHeader.slice(7).trim();
  if (!RAW_TOKEN_RE.test(rawToken)) {
    return jsonResp(req, 401, { error: "Invalid or expired token" });
  }

  const sb = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const tokenHash = await sha256Hex(rawToken);
  const { data: tok, error: tokErr } = await sb
    .from("tempo_api_tokens")
    .select("id,user_id,scopes,expires_at,revoked,last_used_at")
    .eq("token_hash", tokenHash)
    .maybeSingle();

  if (tokErr || !tok || tok.revoked === true) {
    return jsonResp(req, 401, { error: "Invalid or expired token" });
  }

  const expMs = tok.expires_at ? Date.parse(tok.expires_at) : NaN;
  if (!Number.isFinite(expMs) || expMs <= Date.now()) {
    return jsonResp(req, 401, { error: "Invalid or expired token" });
  }

  const userId: string = tok.user_id;
  const scopes = new Set<string>(Array.isArray(tok.scopes) ? tok.scopes : []);

  if (!checkRateLimit(`tok:${tok.id}`) || !checkRateLimit(`usr:${userId}`)) {
    return jsonResp(req, 429, { error: "Rate limit exceeded" });
  }

  // Throttle last_used_at touch to once per 60s to avoid row-lock contention
  const lastUsedMs = tok.last_used_at ? Date.parse(tok.last_used_at) : 0;
  if (!Number.isFinite(lastUsedMs) || Date.now() - lastUsedMs >= LAST_USED_TOUCH_INTERVAL_MS) {
    await sb
      .from("tempo_api_tokens")
      .update({ last_used_at: new Date().toISOString() })
      .eq("id", tok.id)
      .eq("revoked", false);
  }

  // ---------- GET: Read Snapshot ----------
  if (req.method === "GET") {
    if (!scopes.has("read")) {
      return jsonResp(req, 403, { error: "Token lacks 'read' scope" });
    }
    const url = new URL(req.url);
    const limitParam = url.searchParams.get("limit");
    const offsetParam = url.searchParams.get("offset");
    const fromParam = url.searchParams.get("from");

    const limit = limitParam === null ? 100 : parseStrictInt(limitParam, 1, 500);
    const offset = offsetParam === null ? 0 : parseStrictInt(offsetParam, 0, 50_000);
    if (limit === null || offset === null) {
      return jsonResp(req, 400, { error: "Invalid limit or offset query parameter" });
    }

    let evQuery = sb
      .from("tempo_events")
      .select(EVENT_COLS)
      .eq("user_id", userId)
      .eq("deleted", false)
      .order("start_at", { ascending: true })
      .range(offset, offset + limit - 1);

    if (fromParam && fromParam !== "all") {
      const parsedFrom = parseIsoTimestamp(fromParam);
      if (!parsedFrom) return jsonResp(req, 400, { error: "Invalid 'from' ISO timestamp" });
      evQuery = evQuery.gte("end_at", parsedFrom.iso);
    }

    const [evRes, tRes, fRes, cRes, rRes, pRes] = await Promise.all([
      evQuery,
      sb
        .from("tempo_tasks")
        .select(TASK_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("created_at", { ascending: false })
        .range(offset, offset + limit - 1),
      sb
        .from("tempo_focus_logs")
        .select(FOCUS_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("logged_date", { ascending: false })
        .range(offset, offset + limit - 1),
      sb
        .from("tempo_categories")
        .select(CATEGORY_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("id", { ascending: true }),
      sb
        .from("tempo_reports")
        .select(REPORT_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("updated_at", { ascending: false })
        .range(0, 99),
      sb.from("tempo_preferences").select(PREF_COLS).eq("user_id", userId).maybeSingle(),
    ]);

    if (evRes.error || tRes.error || fRes.error) {
      return jsonResp(req, 500, { error: "Failed to read calendar data" });
    }

    return jsonResp(req, 200, {
      events: evRes.data ?? [],
      tasks: tRes.data ?? [],
      focus_logs: fRes.data ?? [],
      categories: cRes.error ? [] : (cRes.data ?? []),
      reports: rRes.error ? [] : (rRes.data ?? []),
      preferences: pRes.error ? null : (pRes.data ?? null),
      pagination: { limit, offset },
    });
  }

  // ---------- POST: Full Action Router ----------
  const ct = (req.headers.get("content-type") || "").toLowerCase();
  if (!ct.includes("application/json")) {
    return jsonResp(req, 415, { error: "Content-Type must be application/json" });
  }

  const rawBody = await readBodyWithLimit(req);
  if (rawBody === null) {
    return jsonResp(req, 413, { error: "Request body too large or invalid UTF-8" });
  }

  let body: Record<string, unknown>;
  try {
    const parsed = JSON.parse(rawBody);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return jsonResp(req, 400, { error: "JSON body must be an object" });
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return jsonResp(req, 400, { error: "Malformed JSON body" });
  }

  const action = typeof body.action === "string" ? body.action.trim() : "";

  const requireScope = (needed: "read" | "write" | "delete"): Response | null => {
    if (!scopes.has(needed)) {
      return jsonResp(req, 403, { error: `Token lacks '${needed}' scope` });
    }
    return null;
  };

  async function validateEventInsert(item: Record<string, unknown>): Promise<
    { ok: true; row: Record<string, unknown> } | { ok: false; error: string }
  > {
    const title = cleanText(item.title, 200);
    if (!title || !hasVisibleText(title)) return { ok: false, error: "Invalid title" };
    const start = parseIsoTimestamp(item.start_at);
    const end = parseIsoTimestamp(item.end_at);
    if (!start || !end) return { ok: false, error: "Invalid start_at or end_at ISO timestamp" };
    if (end.ms <= start.ms) return { ok: false, error: "end_at must be strictly after start_at" };
    if (end.ms - start.ms > 366 * 86_400_000) {
      return { ok: false, error: "Event duration cannot exceed 366 days" };
    }
    const tz = item.tz === undefined ? "UTC" : cleanText(item.tz, 64);
    if (!tz || !isValidIanaTz(tz)) return { ok: false, error: "Invalid IANA timezone" };

    const cat = item.category === undefined ? "focus" : parseSlug(item.category);
    if (!cat) return { ok: false, error: "Invalid category slug (lowercase alphanumeric/underscore/hyphen)" };

    const color = parseColorHex(item.color_hex);
    if (!color.ok) return { ok: false, error: "Invalid color_hex (expected #RRGGBB or null)" };

    const loc = item.location === undefined ? "" : cleanText(item.location, 200);
    if (loc === null) return { ok: false, error: "Invalid location" };
    const notes = item.notes === undefined ? "" : cleanText(item.notes, 4000);
    if (notes === null) return { ok: false, error: "Invalid notes" };
    const rec = item.recurrence === undefined ? "none" : cleanText(item.recurrence, 16);
    if (!rec || !VALID_RECURRENCES.has(rec)) return { ok: false, error: "Invalid recurrence" };

    const remMins = parseReminderMins(item.reminder_mins, 30);
    if (!remMins.ok) return { ok: false, error: "Invalid reminder_mins (expected 0..10080 or null)" };
    const remMode = parseReminderMode(item.reminder_mode, "notification");
    if (!remMode.ok) return { ok: false, error: "Invalid reminder_mode (expected notification or alarm)" };
    if (item.is_all_day !== undefined && typeof item.is_all_day !== "boolean") {
      return { ok: false, error: "Invalid is_all_day (expected boolean)" };
    }
    if (item.completed !== undefined && typeof item.completed !== "boolean") {
      return { ok: false, error: "Invalid completed (expected boolean)" };
    }

    return {
      ok: true,
      row: {
        user_id: userId,
        title,
        start_at: start.iso,
        end_at: end.iso,
        tz,
        category: cat,
        color_hex: color.value,
        location: loc,
        notes,
        recurrence: rec,
        reminder_mins: remMins.value,
        reminder_mode: remMode.value,
        is_all_day: item.is_all_day === true,
        completed: item.completed === true,
        deleted: false,
      },
    };
  }

  switch (action) {
    // ===== DISCOVERY =====
    case "help":
    case "capabilities": {
      const denied = requireScope("read");
      if (denied) return denied;
      return jsonResp(req, 200, buildHelpPayload());
    }

    // ===== EVENTS =====
    case "list_events": {
      const denied = requireScope("read");
      if (denied) return denied;
      const limit = body.limit === undefined ? 100 : parseStrictInt(body.limit, 1, 200);
      const offset = body.offset === undefined ? 0 : parseStrictInt(body.offset, 0, 50_000);
      if (limit === null || offset === null) return jsonResp(req, 400, { error: "Invalid limit or offset" });

      let q = sb
        .from("tempo_events")
        .select(EVENT_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("start_at", { ascending: true })
        .range(offset, offset + limit);

      if (body.from !== undefined) {
        const f = parseIsoTimestamp(body.from);
        if (!f) return jsonResp(req, 400, { error: "Invalid 'from' timestamp" });
        q = q.gte("end_at", f.iso);
      }
      if (body.to !== undefined) {
        const t = parseIsoTimestamp(body.to);
        if (!t) return jsonResp(req, 400, { error: "Invalid 'to' timestamp" });
        q = q.lte("start_at", t.iso);
      }
      if (body.category !== undefined) {
        const cat = parseSlug(body.category);
        if (!cat) return jsonResp(req, 400, { error: "Invalid category" });
        q = q.eq("category", cat);
      }
      const { data, error } = await q;
      if (error) return jsonResp(req, 500, { error: "Failed to list events" });
      const rows = data ?? [];
      return jsonResp(req, 200, {
        events: rows.slice(0, limit),
        has_more: rows.length > limit,
      });
    }

    case "search_events": {
      const denied = requireScope("read");
      if (denied) return denied;
      const query = cleanText(body.query, 100);
      if (!query || !hasVisibleText(query)) return jsonResp(req, 400, { error: "Invalid search query" });
      const limit = body.limit === undefined ? 50 : parseStrictInt(body.limit, 1, 100);
      if (limit === null) return jsonResp(req, 400, { error: "Invalid limit" });
      const pattern = `%${escapeIlike(query)}%`;

      const { data, error } = await sb
        .from("tempo_events")
        .select(EVENT_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .or(`title.ilike.${pattern},notes.ilike.${pattern},location.ilike.${pattern}`)
        .order("start_at", { ascending: true })
        .limit(limit);
      if (error) return jsonResp(req, 500, { error: "Search failed" });
      return jsonResp(req, 200, { events: data ?? [] });
    }

    case "get_event": {
      const denied = requireScope("read");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid event id" });
      }
      const { data, error } = await sb
        .from("tempo_events")
        .select(EVENT_COLS)
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to fetch event" });
      if (!data) return jsonResp(req, 404, { error: "Event not found" });
      return jsonResp(req, 200, { event: data });
    }

    case "add_event": {
      const denied = requireScope("write");
      if (denied) return denied;
      const v = await validateEventInsert(body);
      if (!v.ok) return jsonResp(req, 400, { error: v.error });
      const { data, error } = await sb
        .from("tempo_events")
        .insert(v.row)
        .select(EVENT_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to create event" });
      return jsonResp(req, 201, { event: data });
    }

    case "bulk_add_events": {
      const denied = requireScope("write");
      if (denied) return denied;
      if (!Array.isArray(body.events) || body.events.length === 0 || body.events.length > 25) {
        return jsonResp(req, 400, { error: "events must be an array of 1..25 items" });
      }
      const rows: Record<string, unknown>[] = [];
      for (let i = 0; i < body.events.length; i++) {
        const item = body.events[i];
        if (!item || typeof item !== "object" || Array.isArray(item)) {
          return jsonResp(req, 400, { error: `Item ${i} must be an object` });
        }
        const v = await validateEventInsert(item as Record<string, unknown>);
        if (!v.ok) return jsonResp(req, 400, { error: `Item ${i}: ${v.error}` });
        rows.push(v.row);
      }
      const { data, error } = await sb.from("tempo_events").insert(rows).select(EVENT_COLS);
      if (error) return jsonResp(req, 500, { error: "Bulk event insert failed" });
      return jsonResp(req, 201, { events: data ?? [] });
    }

    case "update_event": {
      const denied = requireScope("write");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid event id" });
      }
      const { data: existing, error: exErr } = await sb
        .from("tempo_events")
        .select(EVENT_COLS)
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .maybeSingle();
      if (exErr) return jsonResp(req, 500, { error: "Failed to load event" });
      if (!existing) return jsonResp(req, 404, { error: "Event not found" });

      const patch: Record<string, unknown> = Object.create(null);
      let startMs = Date.parse(existing.start_at);
      let endMs = Date.parse(existing.end_at);

      if (body.title !== undefined) {
        const t = cleanText(body.title, 200);
        if (!t || !hasVisibleText(t)) return jsonResp(req, 400, { error: "Invalid title" });
        patch.title = t;
      }
      if (body.start_at !== undefined) {
        const s = parseIsoTimestamp(body.start_at);
        if (!s) return jsonResp(req, 400, { error: "Invalid start_at" });
        patch.start_at = s.iso;
        startMs = s.ms;
      }
      if (body.end_at !== undefined) {
        const e = parseIsoTimestamp(body.end_at);
        if (!e) return jsonResp(req, 400, { error: "Invalid end_at" });
        patch.end_at = e.iso;
        endMs = e.ms;
      }
      if (endMs <= startMs) return jsonResp(req, 400, { error: "end_at must be strictly after start_at" });
      if (endMs - startMs > 366 * 86_400_000) {
        return jsonResp(req, 400, { error: "Event duration cannot exceed 366 days" });
      }
      if (body.tz !== undefined) {
        const tz = cleanText(body.tz, 64);
        if (!tz || !isValidIanaTz(tz)) return jsonResp(req, 400, { error: "Invalid timezone" });
        patch.tz = tz;
      }
      if (body.category !== undefined) {
        const c = parseSlug(body.category);
        if (!c) return jsonResp(req, 400, { error: "Invalid category" });
        patch.category = c;
      }
      if (Object.prototype.hasOwnProperty.call(body, "color_hex")) {
        const col = parseColorHex(body.color_hex);
        if (!col.ok) return jsonResp(req, 400, { error: "Invalid color_hex" });
        patch.color_hex = col.value;
      }
      if (body.location !== undefined) {
        const l = cleanText(body.location, 200);
        if (l === null) return jsonResp(req, 400, { error: "Invalid location" });
        patch.location = l;
      }
      if (body.notes !== undefined) {
        const n = cleanText(body.notes, 4000);
        if (n === null) return jsonResp(req, 400, { error: "Invalid notes" });
        patch.notes = n;
      }
      if (body.recurrence !== undefined) {
        const r = cleanText(body.recurrence, 16);
        if (!r || !VALID_RECURRENCES.has(r)) return jsonResp(req, 400, { error: "Invalid recurrence" });
        patch.recurrence = r;
      }
      if (Object.prototype.hasOwnProperty.call(body, "reminder_mins")) {
        const rm = parseReminderMins(body.reminder_mins, null);
        if (!rm.ok) return jsonResp(req, 400, { error: "Invalid reminder_mins (0..10080 or null)" });
        patch.reminder_mins = rm.value;
      }
      if (body.reminder_mode !== undefined) {
        const rmode = parseReminderMode(body.reminder_mode);
        if (!rmode.ok) return jsonResp(req, 400, { error: "Invalid reminder_mode (notification or alarm)" });
        patch.reminder_mode = rmode.value;
      }
      if (body.is_all_day !== undefined) {
        if (typeof body.is_all_day !== "boolean") return jsonResp(req, 400, { error: "Invalid is_all_day" });
        patch.is_all_day = body.is_all_day;
      }
      if (body.completed !== undefined) {
        if (typeof body.completed !== "boolean") return jsonResp(req, 400, { error: "Invalid completed" });
        patch.completed = body.completed;
      }

      if (Object.keys(patch).length === 0) {
        return jsonResp(req, 400, { error: "No updatable fields provided" });
      }

      const { data, error } = await sb
        .from("tempo_events")
        .update(patch)
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select(EVENT_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to update event" });
      return jsonResp(req, 200, { event: data });
    }

    case "reschedule_event": {
      const denied = requireScope("write");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid event id" });
      }
      const { data: existing, error: exErr } = await sb
        .from("tempo_events")
        .select(EVENT_COLS)
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .maybeSingle();
      if (exErr) return jsonResp(req, 500, { error: "Failed to load event" });
      if (!existing) return jsonResp(req, 404, { error: "Event not found" });

      const origStartMs = Date.parse(existing.start_at);
      const origDurMs = Math.max(15 * 60_000, Date.parse(existing.end_at) - origStartMs);

      let newStartMs: number;
      if (body.new_start_at !== undefined) {
        const p = parseIsoTimestamp(body.new_start_at);
        if (!p) return jsonResp(req, 400, { error: "Invalid new_start_at" });
        newStartMs = p.ms;
      } else if (body.delta_minutes !== undefined) {
        const dm = parseStrictInt(body.delta_minutes, -525_600, 525_600);
        if (dm === null) return jsonResp(req, 400, { error: "Invalid delta_minutes" });
        newStartMs = origStartMs + dm * 60_000;
      } else {
        return jsonResp(req, 400, { error: "Provide new_start_at or delta_minutes" });
      }

      const newEndMs = newStartMs + origDurMs;
      if (newStartMs < MIN_TS_MS || newEndMs > MAX_TS_MS) {
        return jsonResp(req, 400, { error: "Rescheduled timestamp out of bounds" });
      }

      const { data, error } = await sb
        .from("tempo_events")
        .update({
          start_at: new Date(newStartMs).toISOString(),
          end_at: new Date(newEndMs).toISOString(),
        })
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select(EVENT_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to reschedule event" });
      return jsonResp(req, 200, { event: data });
    }

    case "split_event": {
      const denied = requireScope("write");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid event id" });
      }
      const breakMins = body.break_mins === undefined ? 0 : parseStrictInt(body.break_mins, 0, 120);
      if (breakMins === null) return jsonResp(req, 400, { error: "Invalid break_mins (0..120)" });

      const { data: existing, error: exErr } = await sb
        .from("tempo_events")
        .select(EVENT_COLS)
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .maybeSingle();
      if (exErr) return jsonResp(req, 500, { error: "Failed to load event" });
      if (!existing) return jsonResp(req, 404, { error: "Event not found" });

      const sMs = Date.parse(existing.start_at);
      const eMs = Date.parse(existing.end_at);
      const breakMs = breakMins * 60_000;
      let splitMs: number;
      if (body.split_at !== undefined) {
        const sp = parseIsoTimestamp(body.split_at);
        if (!sp) return jsonResp(req, 400, { error: "Invalid split_at" });
        splitMs = sp.ms;
      } else {
        splitMs = Math.floor((sMs + eMs - breakMs) / 2);
      }
      const secondStartMs = splitMs + breakMs;
      if (splitMs <= sMs || secondStartMs >= eMs) {
        return jsonResp(req, 400, { error: "Event is too short to split with the requested break" });
      }

      const firstTitle =
        body.first_title !== undefined
          ? cleanText(body.first_title, 200)
          : `${existing.title} (Part 1)`;
      const secondTitle =
        body.second_title !== undefined
          ? cleanText(body.second_title, 200)
          : `${existing.title} (Part 2)`;
      if (!firstTitle || !hasVisibleText(firstTitle) || !secondTitle || !hasVisibleText(secondTitle)) {
        return jsonResp(req, 400, { error: "Invalid split titles" });
      }

      const { data: firstEv, error: uErr } = await sb
        .from("tempo_events")
        .update({ title: firstTitle, end_at: new Date(splitMs).toISOString() })
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select(EVENT_COLS)
        .single();
      if (uErr) return jsonResp(req, 500, { error: "Failed to update first half of split" });

      const { data: secondEv, error: iErr } = await sb
        .from("tempo_events")
        .insert({
          user_id: userId,
          title: secondTitle,
          start_at: new Date(secondStartMs).toISOString(),
          end_at: existing.end_at,
          tz: existing.tz,
          category: existing.category,
          color_hex: existing.color_hex,
          location: existing.location,
          notes: existing.notes,
          recurrence: existing.recurrence,
          reminder_mins: existing.reminder_mins ?? 30,
          reminder_mode: existing.reminder_mode ?? "notification",
          is_all_day: existing.is_all_day ?? false,
          completed: existing.completed ?? false,
          deleted: false,
        })
        .select(EVENT_COLS)
        .single();
      if (iErr) return jsonResp(req, 500, { error: "Failed to insert second half of split" });
      return jsonResp(req, 200, { first: firstEv, second: secondEv });
    }

    case "delete_event": {
      const denied = requireScope("delete");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid event id" });
      }
      const { data, error } = await sb
        .from("tempo_events")
        .update({ deleted: true })
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select("id")
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to delete event" });
      if (!data) return jsonResp(req, 404, { error: "Event not found" });
      return jsonResp(req, 200, { deleted: true, id: data.id });
    }

    // ===== TASKS =====
    case "list_tasks": {
      const denied = requireScope("read");
      if (denied) return denied;
      const limit = body.limit === undefined ? 100 : parseStrictInt(body.limit, 1, 200);
      const offset = body.offset === undefined ? 0 : parseStrictInt(body.offset, 0, 50_000);
      if (limit === null || offset === null) return jsonResp(req, 400, { error: "Invalid limit or offset" });

      let q = sb
        .from("tempo_tasks")
        .select(TASK_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("created_at", { ascending: false })
        .range(offset, offset + limit);

      if (typeof body.done === "boolean") q = q.eq("done", body.done);
      if (typeof body.mit === "boolean") q = q.eq("mit", body.mit);
      if (body.priority !== undefined) {
        if (typeof body.priority !== "string" || !VALID_PRIORITIES.has(body.priority)) {
          return jsonResp(req, 400, { error: "Invalid priority" });
        }
        q = q.eq("priority", body.priority);
      }
      if (body.category !== undefined) {
        const c = parseSlug(body.category);
        if (!c) return jsonResp(req, 400, { error: "Invalid category" });
        q = q.eq("category", c);
      }
      const { data, error } = await q;
      if (error) return jsonResp(req, 500, { error: "Failed to list tasks" });
      const rows = data ?? [];
      return jsonResp(req, 200, { tasks: rows.slice(0, limit), has_more: rows.length > limit });
    }

    case "add_task": {
      const denied = requireScope("write");
      if (denied) return denied;
      const title = cleanText(body.title, 200);
      if (!title || !hasVisibleText(title)) return jsonResp(req, 400, { error: "Invalid task title" });

      const priority = body.priority === undefined ? "P2" : body.priority;
      if (typeof priority !== "string" || !VALID_PRIORITIES.has(priority)) {
        return jsonResp(req, 400, { error: "Invalid priority (P1..P4)" });
      }
      const duration = body.duration_mins === undefined ? 30 : parseStrictInt(body.duration_mins, 1, 1440);
      if (duration === null) return jsonResp(req, 400, { error: "Invalid duration_mins (1..1440)" });

      const category = body.category === undefined ? "general" : parseSlug(body.category);
      if (!category) return jsonResp(req, 400, { error: "Invalid category" });

      const recurrence = body.recurrence === undefined ? "none" : cleanText(body.recurrence, 16);
      if (!recurrence || !VALID_RECURRENCES.has(recurrence)) {
        return jsonResp(req, 400, { error: "Invalid recurrence" });
      }
      const mit = body.mit === undefined ? false : body.mit;
      if (typeof mit !== "boolean") return jsonResp(req, 400, { error: "Invalid mit boolean" });

      const notes = body.notes === undefined ? "" : cleanText(body.notes, 4000);
      if (notes === null) return jsonResp(req, 400, { error: "Invalid notes" });

      const { data, error } = await sb
        .from("tempo_tasks")
        .insert({
          user_id: userId,
          title,
          done: false,
          priority,
          duration_mins: duration,
          category,
          recurrence,
          mit,
          notes,
          deleted: false,
        })
        .select(TASK_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to create task" });
      return jsonResp(req, 201, { task: data });
    }

    case "update_task": {
      const denied = requireScope("write");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid task id" });
      }
      const patch: Record<string, unknown> = Object.create(null);
      if (body.title !== undefined) {
        const t = cleanText(body.title, 200);
        if (!t || !hasVisibleText(t)) return jsonResp(req, 400, { error: "Invalid title" });
        patch.title = t;
      }
      if (body.priority !== undefined) {
        if (typeof body.priority !== "string" || !VALID_PRIORITIES.has(body.priority)) {
          return jsonResp(req, 400, { error: "Invalid priority" });
        }
        patch.priority = body.priority;
      }
      if (body.duration_mins !== undefined) {
        const d = parseStrictInt(body.duration_mins, 1, 1440);
        if (d === null) return jsonResp(req, 400, { error: "Invalid duration_mins" });
        patch.duration_mins = d;
      }
      if (body.category !== undefined) {
        const c = parseSlug(body.category);
        if (!c) return jsonResp(req, 400, { error: "Invalid category" });
        patch.category = c;
      }
      if (body.recurrence !== undefined) {
        const r = cleanText(body.recurrence, 16);
        if (!r || !VALID_RECURRENCES.has(r)) return jsonResp(req, 400, { error: "Invalid recurrence" });
        patch.recurrence = r;
      }
      if (body.mit !== undefined) {
        if (typeof body.mit !== "boolean") return jsonResp(req, 400, { error: "Invalid mit" });
        patch.mit = body.mit;
      }
      if (body.done !== undefined) {
        if (typeof body.done !== "boolean") return jsonResp(req, 400, { error: "Invalid done" });
        patch.done = body.done;
      }
      if (body.notes !== undefined) {
        const n = cleanText(body.notes, 4000);
        if (n === null) return jsonResp(req, 400, { error: "Invalid notes" });
        patch.notes = n;
      }
      if (Object.keys(patch).length === 0) {
        return jsonResp(req, 400, { error: "No updatable fields provided" });
      }
      const { data, error } = await sb
        .from("tempo_tasks")
        .update(patch)
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select(TASK_COLS)
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to update task" });
      if (!data) return jsonResp(req, 404, { error: "Task not found" });
      return jsonResp(req, 200, { task: data });
    }

    case "toggle_task": {
      const denied = requireScope("write");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id) || typeof body.done !== "boolean") {
        return jsonResp(req, 400, { error: "Invalid id or done boolean" });
      }
      const { data, error } = await sb
        .from("tempo_tasks")
        .update({ done: body.done })
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select(TASK_COLS)
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to toggle task" });
      if (!data) return jsonResp(req, 404, { error: "Task not found" });
      return jsonResp(req, 200, { task: data });
    }

    case "delete_task": {
      const denied = requireScope("delete");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid task id" });
      }
      const { data, error } = await sb
        .from("tempo_tasks")
        .update({ deleted: true })
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select("id")
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to delete task" });
      if (!data) return jsonResp(req, 404, { error: "Task not found" });
      return jsonResp(req, 200, { deleted: true, id: data.id });
    }

    // ===== FOCUS LOGS =====
    case "list_focus_logs": {
      const denied = requireScope("read");
      if (denied) return denied;
      const limit = body.limit === undefined ? 100 : parseStrictInt(body.limit, 1, 200);
      const offset = body.offset === undefined ? 0 : parseStrictInt(body.offset, 0, 50_000);
      if (limit === null || offset === null) return jsonResp(req, 400, { error: "Invalid limit or offset" });

      let q = sb
        .from("tempo_focus_logs")
        .select(FOCUS_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("logged_date", { ascending: false })
        .range(offset, offset + limit);

      if (body.from_date !== undefined) {
        const fd = parseDateYmd(body.from_date);
        if (!fd) return jsonResp(req, 400, { error: "Invalid from_date" });
        q = q.gte("logged_date", fd);
      }
      if (body.to_date !== undefined) {
        const td = parseDateYmd(body.to_date);
        if (!td) return jsonResp(req, 400, { error: "Invalid to_date" });
        q = q.lte("logged_date", td);
      }
      const { data, error } = await q;
      if (error) return jsonResp(req, 500, { error: "Failed to list focus logs" });
      const rows = data ?? [];
      return jsonResp(req, 200, { focus_logs: rows.slice(0, limit), has_more: rows.length > limit });
    }

    case "log_focus": {
      const denied = requireScope("write");
      if (denied) return denied;
      const title = cleanText(body.title, 200);
      if (!title || !hasVisibleText(title)) return jsonResp(req, 400, { error: "Invalid focus title" });
      const minutes = parseStrictInt(body.minutes, 1, 1440);
      if (minutes === null) return jsonResp(req, 400, { error: "Invalid minutes (1..1440)" });
      const category = body.category === undefined ? "focus" : parseSlug(body.category);
      if (!category) return jsonResp(req, 400, { error: "Invalid category" });
      const mode = body.mode === undefined ? "pomodoro" : cleanText(body.mode, 24);
      if (!mode || !VALID_FOCUS_MODES.has(mode)) return jsonResp(req, 400, { error: "Invalid focus mode" });

      let loggedDate: string;
      if (body.logged_date !== undefined) {
        const parsedDate = parseDateYmd(body.logged_date);
        if (!parsedDate) return jsonResp(req, 400, { error: "Invalid logged_date (YYYY-MM-DD)" });
        loggedDate = parsedDate;
      } else {
        let tz = "UTC";
        if (body.tz !== undefined) {
          const t = cleanText(body.tz, 64);
          if (!t || !isValidIanaTz(t)) return jsonResp(req, 400, { error: "Invalid tz" });
          tz = t;
        } else {
          const { data: pref } = await sb
            .from("tempo_preferences")
            .select("tz")
            .eq("user_id", userId)
            .maybeSingle();
          if (pref?.tz && isValidIanaTz(pref.tz)) tz = pref.tz;
        }
        loggedDate = todayInTz(tz);
      }

      const { data, error } = await sb
        .from("tempo_focus_logs")
        .insert({
          user_id: userId,
          title,
          minutes,
          category,
          mode,
          logged_date: loggedDate,
          deleted: false,
        })
        .select(FOCUS_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to log focus session" });
      return jsonResp(req, 201, { focus_log: data });
    }

    case "delete_focus_log": {
      const denied = requireScope("delete");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid focus log id" });
      }
      const { data, error } = await sb
        .from("tempo_focus_logs")
        .update({ deleted: true })
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select("id")
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to delete focus log" });
      if (!data) return jsonResp(req, 404, { error: "Focus log not found" });
      return jsonResp(req, 200, { deleted: true, id: data.id });
    }

    // ===== CATEGORIES & CUSTOM HEX COLORS =====
    case "list_categories": {
      const denied = requireScope("read");
      if (denied) return denied;
      const { data, error } = await sb
        .from("tempo_categories")
        .select(CATEGORY_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("id", { ascending: true });
      if (error) return jsonResp(req, 500, { error: "Failed to list categories" });
      return jsonResp(req, 200, { categories: data ?? [] });
    }

    case "upsert_category": {
      const denied = requireScope("write");
      if (denied) return denied;
      const label = cleanText(body.label, 40);
      if (!label || !hasVisibleText(label)) return jsonResp(req, 400, { error: "Invalid category label" });
      const rawId = body.id !== undefined ? body.id : label.toLowerCase().replace(/\s+/g, "_");
      const id = parseSlug(rawId);
      if (!id) return jsonResp(req, 400, { error: "Invalid category id slug" });
      const col = parseColorHex(body.color_hex);
      if (!col.ok || !col.value) return jsonResp(req, 400, { error: "color_hex (#RRGGBB) is required" });

      const { data, error } = await sb
        .from("tempo_categories")
        .upsert(
          { user_id: userId, id, label, color_hex: col.value, deleted: false },
          { onConflict: "user_id,id" },
        )
        .select(CATEGORY_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to upsert category" });
      return jsonResp(req, 200, { category: data });
    }

    case "delete_category": {
      const denied = requireScope("delete");
      if (denied) return denied;
      const id = parseSlug(body.id);
      if (!id) return jsonResp(req, 400, { error: "Invalid category id" });
      const { data, error } = await sb
        .from("tempo_categories")
        .update({ deleted: true })
        .eq("user_id", userId)
        .eq("id", id)
        .eq("deleted", false)
        .select("id")
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to delete category" });
      if (!data) return jsonResp(req, 404, { error: "Category not found" });
      return jsonResp(req, 200, { deleted: true, id: data.id });
    }

    // ===== REPORTS =====
    case "list_reports": {
      const denied = requireScope("read");
      if (denied) return denied;
      const { data, error } = await sb
        .from("tempo_reports")
        .select(REPORT_COLS)
        .eq("user_id", userId)
        .eq("deleted", false)
        .order("updated_at", { ascending: false })
        .limit(100);
      if (error) return jsonResp(req, 500, { error: "Failed to list reports" });
      return jsonResp(req, 200, { reports: data ?? [] });
    }

    case "create_report": {
      const denied = requireScope("write");
      if (denied) return denied;
      const title = cleanText(body.title, 200);
      if (!title || !hasVisibleText(title)) return jsonResp(req, 400, { error: "Invalid report title" });
      if (!body.config || typeof body.config !== "object" || Array.isArray(body.config)) {
        return jsonResp(req, 400, { error: "config must be a JSON object" });
      }
      if (JSON.stringify(body.config).length > 2048) {
        return jsonResp(req, 400, { error: "config exceeds 2048 bytes" });
      }
      const { data, error } = await sb
        .from("tempo_reports")
        .insert({ user_id: userId, title, config: body.config, deleted: false })
        .select(REPORT_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to create report" });
      return jsonResp(req, 201, { report: data });
    }

    case "delete_report": {
      const denied = requireScope("delete");
      if (denied) return denied;
      if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
        return jsonResp(req, 400, { error: "Invalid report id" });
      }
      const { data, error } = await sb
        .from("tempo_reports")
        .update({ deleted: true })
        .eq("user_id", userId)
        .eq("id", body.id)
        .eq("deleted", false)
        .select("id")
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to delete report" });
      if (!data) return jsonResp(req, 404, { error: "Report not found" });
      return jsonResp(req, 200, { deleted: true, id: data.id });
    }

    // ===== PREFERENCES & SMART AI HELPERS =====
    case "get_preferences": {
      const denied = requireScope("read");
      if (denied) return denied;
      const { data, error } = await sb
        .from("tempo_preferences")
        .select(PREF_COLS)
        .eq("user_id", userId)
        .maybeSingle();
      if (error) return jsonResp(req, 500, { error: "Failed to load preferences" });
      return jsonResp(req, 200, {
        preferences: data ?? { tz: "UTC", wake_minute: 420, sleep_minute: 1380, buffer_mins: 5 },
      });
    }

    case "update_preferences": {
      const denied = requireScope("write");
      if (denied) return denied;
      const { data: current } = await sb
        .from("tempo_preferences")
        .select(PREF_COLS)
        .eq("user_id", userId)
        .maybeSingle();

      let tz = current?.tz ?? "UTC";
      let wakeMinute = current?.wake_minute ?? 420;
      let sleepMinute = current?.sleep_minute ?? 1380;
      let bufferMins = current?.buffer_mins ?? 5;

      if (body.tz !== undefined) {
        const t = cleanText(body.tz, 64);
        if (!t || !isValidIanaTz(t)) return jsonResp(req, 400, { error: "Invalid timezone" });
        tz = t;
      }
      if (body.wake_minute !== undefined) {
        const w = parseStrictInt(body.wake_minute, 0, 1439);
        if (w === null) return jsonResp(req, 400, { error: "Invalid wake_minute (0..1439)" });
        wakeMinute = w;
      }
      if (body.sleep_minute !== undefined) {
        const sl = parseStrictInt(body.sleep_minute, 1, 1440);
        if (sl === null) return jsonResp(req, 400, { error: "Invalid sleep_minute (1..1440)" });
        sleepMinute = sl;
      }
      if (sleepMinute <= wakeMinute) {
        return jsonResp(req, 400, { error: "sleep_minute must be greater than wake_minute" });
      }
      if (body.buffer_mins !== undefined) {
        const b = parseStrictInt(body.buffer_mins, 0, 120);
        if (b === null) return jsonResp(req, 400, { error: "Invalid buffer_mins (0..120)" });
        bufferMins = b;
      }

      const { data, error } = await sb
        .from("tempo_preferences")
        .upsert(
          {
            user_id: userId,
            tz,
            wake_minute: wakeMinute,
            sleep_minute: sleepMinute,
            buffer_mins: bufferMins,
          },
          { onConflict: "user_id" },
        )
        .select(PREF_COLS)
        .single();
      if (error) return jsonResp(req, 500, { error: "Failed to update preferences" });
      return jsonResp(req, 200, { preferences: data });
    }

    case "find_free_slots": {
      const denied = requireScope("read");
      if (denied) return denied;
      const dateStr = parseDateYmd(body.date);
      if (!dateStr) return jsonResp(req, 400, { error: "date (YYYY-MM-DD) is required" });
      const minDur = body.min_duration_mins === undefined ? 30 : parseStrictInt(body.min_duration_mins, 5, 720);
      if (minDur === null) return jsonResp(req, 400, { error: "Invalid min_duration_mins (5..720)" });
      const limit = body.limit === undefined ? 20 : parseStrictInt(body.limit, 1, 50);
      if (limit === null) return jsonResp(req, 400, { error: "Invalid limit (1..50)" });

      const { data: pref } = await sb
        .from("tempo_preferences")
        .select(PREF_COLS)
        .eq("user_id", userId)
        .maybeSingle();

      const wakeMinute =
        body.wake_minute !== undefined
          ? parseStrictInt(body.wake_minute, 0, 1439)
          : (pref?.wake_minute ?? 420);
      const sleepMinute =
        body.sleep_minute !== undefined
          ? parseStrictInt(body.sleep_minute, 1, 1440)
          : (pref?.sleep_minute ?? 1380);
      const bufferMins =
        body.buffer_mins !== undefined
          ? parseStrictInt(body.buffer_mins, 0, 120)
          : (pref?.buffer_mins ?? 5);
      if (wakeMinute === null || sleepMinute === null || bufferMins === null || sleepMinute <= wakeMinute) {
        return jsonResp(req, 400, { error: "Invalid wake/sleep/buffer bounds" });
      }

      const dayStartUtcMs = Date.parse(`${dateStr}T00:00:00.000Z`) + wakeMinute * 60_000;
      const dayEndUtcMs = Date.parse(`${dateStr}T00:00:00.000Z`) + sleepMinute * 60_000;

      const { data: evs, error: evErr } = await sb
        .from("tempo_events")
        .select("start_at,end_at")
        .eq("user_id", userId)
        .eq("deleted", false)
        .lt("start_at", new Date(dayEndUtcMs).toISOString())
        .gt("end_at", new Date(dayStartUtcMs).toISOString());
      if (evErr) return jsonResp(req, 500, { error: "Failed to query events for free slots" });

      const slots = computeFreeSlotsForRange({
        dayStartUtcMs,
        dayEndUtcMs,
        busyIntervals: (evs ?? []).map((e) => ({
          startMs: Date.parse(e.start_at),
          endMs: Date.parse(e.end_at),
        })),
        minDurationMins: minDur,
        bufferMins,
        limit,
      });

      return jsonResp(req, 200, {
        date: dateStr,
        slots,
        used_bounds: { wake_minute: wakeMinute, sleep_minute: sleepMinute, buffer_mins: bufferMins },
      });
    }

    case "daily_summary":
    case "day_briefing": {
      const denied = requireScope("read");
      if (denied) return denied;
      const { data: pref } = await sb
        .from("tempo_preferences")
        .select("tz")
        .eq("user_id", userId)
        .maybeSingle();

      const tz =
        body.tz !== undefined
          ? cleanText(body.tz, 64)
          : (pref?.tz && isValidIanaTz(pref.tz) ? pref.tz : "UTC");
      if (!tz || !isValidIanaTz(tz)) return jsonResp(req, 400, { error: "Invalid timezone" });

      const dateStr = body.date !== undefined ? parseDateYmd(body.date) : todayInTz(tz);
      if (!dateStr) return jsonResp(req, 400, { error: "Invalid date (YYYY-MM-DD)" });

      const dayStartIso = `${dateStr}T00:00:00.000Z`;
      const dayEndIso = `${dateStr}T23:59:59.999Z`;

      const [evRes, tRes, fRes] = await Promise.all([
        sb
          .from("tempo_events")
          .select(EVENT_COLS)
          .eq("user_id", userId)
          .eq("deleted", false)
          .lt("start_at", dayEndIso)
          .gt("end_at", dayStartIso)
          .order("start_at", { ascending: true }),
        sb
          .from("tempo_tasks")
          .select(TASK_COLS)
          .eq("user_id", userId)
          .eq("deleted", false),
        sb
          .from("tempo_focus_logs")
          .select(FOCUS_COLS)
          .eq("user_id", userId)
          .eq("deleted", false)
          .eq("logged_date", dateStr),
      ]);
      if (evRes.error || tRes.error || fRes.error) {
        return jsonResp(req, 500, { error: "Failed to build daily summary" });
      }

      const events = evRes.data ?? [];
      const tasks = tRes.data ?? [];
      const logs = fRes.data ?? [];

      let scheduledMins = 0;
      const catMins: Record<string, number> = {};
      for (const e of events) {
        const mins = Math.max(0, Math.round((Date.parse(e.end_at) - Date.parse(e.start_at)) / 60_000));
        scheduledMins += mins;
        catMins[e.category] = (catMins[e.category] ?? 0) + mins;
      }
      const focusMins = logs.reduce((acc, l) => acc + (Number(l.minutes) || 0), 0);
      const pendingTasks = tasks.filter((t) => !t.done);
      const completedTasks = tasks.filter((t) => t.done);

      return jsonResp(req, 200, {
        date: dateStr,
        tz,
        scheduled_minutes: scheduledMins,
        scheduled_hours: Number((scheduledMins / 60).toFixed(2)),
        event_count: events.length,
        focus_minutes: focusMins,
        focus_hours: Number((focusMins / 60).toFixed(2)),
        focus_sessions: logs.length,
        tasks: {
          pending_count: pendingTasks.length,
          mit_pending_count: pendingTasks.filter((t) => t.mit).length,
          completed_count: completedTasks.length,
        },
        top_categories: Object.entries(catMins)
          .sort((a, b) => b[1] - a[1])
          .map(([category, minutes]) => ({ category, minutes })),
        events,
      });
    }

    case "read_all":
    case "export_context": {
      const denied = requireScope("read");
      if (denied) return denied;
      const days = body.days === undefined ? 7 : parseStrictInt(body.days, 1, 30);
      if (days === null) return jsonResp(req, 400, { error: "Invalid days (1..30)" });
      const minFreeMins = body.min_free_mins === undefined ? 30 : parseStrictInt(body.min_free_mins, 15, 240);
      if (minFreeMins === null) return jsonResp(req, 400, { error: "Invalid min_free_mins (15..240)" });
      const includeDone = body.include_done_tasks === true;

      const [evRes, tRes, cRes, pRes] = await Promise.all([
        sb.from("tempo_events").select(EVENT_COLS).eq("user_id", userId).eq("deleted", false).order("start_at", { ascending: true }).limit(500),
        sb.from("tempo_tasks").select(TASK_COLS).eq("user_id", userId).eq("deleted", false).order("created_at", { ascending: false }).limit(500),
        sb.from("tempo_categories").select(CATEGORY_COLS).eq("user_id", userId).eq("deleted", false),
        sb.from("tempo_preferences").select(PREF_COLS).eq("user_id", userId).maybeSingle(),
      ]);
      if (evRes.error || tRes.error) return jsonResp(req, 500, { error: "Failed to read schedule context" });

      const pref = pRes.error ? null : pRes.data;
      const tz = body.tz !== undefined
        ? cleanText(body.tz, 64)
        : (pref?.tz || "UTC");
      if (!tz || !isValidIanaTz(tz)) return jsonResp(req, 400, { error: "Invalid timezone" });

      const wakeMin = typeof pref?.wake_minute === "number" ? pref.wake_minute : 8 * 60;
      const sleepMin = typeof pref?.sleep_minute === "number" ? pref.sleep_minute : 22 * 60;
      const bufferMins = typeof pref?.buffer_mins === "number" ? pref.buffer_mins : 0;

      const now = new Date();
      const baseMs = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate());
      const windowEndMs = baseMs + days * 86_400_000;
      const allEvents = evRes.data ?? [];
      const windowEvents = allEvents.filter((e) => {
        const sMs = Date.parse(e.start_at);
        const eMs = Date.parse(e.end_at);
        if (e.recurrence && e.recurrence !== "none") return true;
        return eMs >= baseMs && sMs <= windowEndMs;
      });

      const freeSlotsByDay: Record<string, Array<{ start_at: string; end_at: string; duration_mins: number }>> = {};
      for (let i = 0; i < days; i++) {
        const d = new Date(baseMs + i * 86_400_000);
        const ymd = d.toISOString().slice(0, 10);
        const dayStartMs = baseMs + i * 86_400_000 + wakeMin * 60_000;
        const dayEndMs = baseMs + i * 86_400_000 + sleepMin * 60_000;
        const busy: Array<{ startMs: number; endMs: number }> = [];
        for (const e of windowEvents) {
          if (e.is_all_day) continue;
          const sMs = Date.parse(e.start_at);
          const eMs = Date.parse(e.end_at);
          if (eMs > dayStartMs && sMs < dayEndMs) {
            busy.push({ startMs: sMs, endMs: eMs });
          }
        }
        freeSlotsByDay[ymd] = computeFreeSlotsForRange({
          dayStartUtcMs: dayStartMs,
          dayEndUtcMs: dayEndMs,
          busyIntervals: busy,
          minDurationMins: minFreeMins,
          bufferMins,
          limit: 20,
        });
      }

      const allTasks = tRes.data ?? [];
      const tasksOut = includeDone ? allTasks : allTasks.filter((t) => !t.done);
      return jsonResp(req, 200, {
        generated_at: now.toISOString(),
        tz,
        window_days: days,
        open_tasks_count: allTasks.filter((t) => !t.done).length,
        completed_tasks_count: allTasks.filter((t) => t.done).length,
        tasks: tasksOut,
        events: windowEvents,
        free_slots_by_day: freeSlotsByDay,
        categories: cRes.error ? [] : (cRes.data ?? []),
        preferences: pref,
      });
    }

    case "apply_schedule_plan":
    case "batch_apply": {
      const denied = requireScope("write");
      if (denied) return denied;

      const addEventsRaw = Array.isArray(body.add_events) ? body.add_events : [];
      const updEventsRaw = Array.isArray(body.update_events) ? body.update_events : [];
      const addTasksRaw = Array.isArray(body.add_tasks) ? body.add_tasks : [];
      const updTasksRaw = Array.isArray(body.update_tasks) ? body.update_tasks : [];
      const delEventIds = Array.isArray(body.delete_event_ids) ? body.delete_event_ids : [];
      const delTaskIds = Array.isArray(body.delete_task_ids) ? body.delete_task_ids : [];

      if (
        addEventsRaw.length > 50 || updEventsRaw.length > 50 ||
        addTasksRaw.length > 50 || updTasksRaw.length > 50 ||
        delEventIds.length > 50 || delTaskIds.length > 50
      ) {
        return jsonResp(req, 400, { error: "Each batch array is limited to 50 items" });
      }
      if ((delEventIds.length > 0 || delTaskIds.length > 0) && !scopes.has("delete")) {
        return jsonResp(req, 403, { error: "Token lacks 'delete' scope for delete_*_ids" });
      }

      // Validate all new events first
      const eventRows: Record<string, unknown>[] = [];
      for (const item of addEventsRaw) {
        if (!item || typeof item !== "object" || Array.isArray(item)) {
          return jsonResp(req, 400, { error: "Each add_events item must be an object" });
        }
        const check = await validateEventInsert(item as Record<string, unknown>);
        if (!check.ok) return jsonResp(req, 400, { error: check.error });
        eventRows.push(check.row);
      }

      const addedEvents: unknown[] = [];
      if (eventRows.length > 0) {
        const { data, error } = await sb.from("tempo_events").insert(eventRows).select(EVENT_COLS);
        if (error) return jsonResp(req, 500, { error: "Failed to insert planned events" });
        if (data) addedEvents.push(...data);
      }

      const updatedEvents: unknown[] = [];
      for (const raw of updEventsRaw) {
        if (!raw || typeof raw !== "object" || Array.isArray(raw)) continue;
        const item = raw as Record<string, unknown>;
        if (typeof item.id !== "string" || !UUID_RE.test(item.id)) {
          return jsonResp(req, 400, { error: "Invalid event id in update_events" });
        }
        const patch: Record<string, unknown> = Object.create(null);
        if (item.title !== undefined) {
          const t = cleanText(item.title, 200);
          if (!t || !hasVisibleText(t)) return jsonResp(req, 400, { error: "Invalid title in update_events" });
          patch.title = t;
        }
        if (item.start_at !== undefined) {
          const st = parseIsoTimestamp(item.start_at);
          if (!st) return jsonResp(req, 400, { error: "Invalid start_at in update_events" });
          patch.start_at = st.iso;
        }
        if (item.end_at !== undefined) {
          const en = parseIsoTimestamp(item.end_at);
          if (!en) return jsonResp(req, 400, { error: "Invalid end_at in update_events" });
          patch.end_at = en.iso;
        }
        if (item.category !== undefined) {
          const c = parseSlug(item.category);
          if (!c) return jsonResp(req, 400, { error: "Invalid category in update_events" });
          patch.category = c;
        }
        if (Object.prototype.hasOwnProperty.call(item, "color_hex")) {
          const col = parseColorHex(item.color_hex);
          if (!col.ok) return jsonResp(req, 400, { error: "Invalid color_hex in update_events" });
          patch.color_hex = col.value;
        }
        if (Object.prototype.hasOwnProperty.call(item, "reminder_mins")) {
          const rm = parseReminderMins(item.reminder_mins, null);
          if (!rm.ok) return jsonResp(req, 400, { error: "Invalid reminder_mins in update_events" });
          patch.reminder_mins = rm.value;
        }
        if (item.reminder_mode !== undefined) {
          const rmode = parseReminderMode(item.reminder_mode);
          if (!rmode.ok) return jsonResp(req, 400, { error: "Invalid reminder_mode in update_events" });
          patch.reminder_mode = rmode.value;
        }
        if (typeof item.is_all_day === "boolean") patch.is_all_day = item.is_all_day;
        if (typeof item.completed === "boolean") patch.completed = item.completed;
        if (Object.keys(patch).length === 0) continue;
        const { data, error } = await sb
          .from("tempo_events")
          .update(patch)
          .eq("user_id", userId)
          .eq("id", item.id)
          .eq("deleted", false)
          .select(EVENT_COLS)
          .maybeSingle();
        if (error) return jsonResp(req, 500, { error: "Failed to update event in batch" });
        if (data) updatedEvents.push(data);
      }

      const addedTasks: unknown[] = [];
      for (const raw of addTasksRaw) {
        if (!raw || typeof raw !== "object" || Array.isArray(raw)) continue;
        const item = raw as Record<string, unknown>;
        const title = cleanText(item.title, 200);
        if (!title || !hasVisibleText(title)) return jsonResp(req, 400, { error: "Invalid task title in add_tasks" });
        const prio = item.priority === undefined ? "P2" : cleanText(item.priority, 4);
        if (!prio || !VALID_PRIORITIES.has(prio)) return jsonResp(req, 400, { error: "Invalid task priority" });
        const dur = item.duration_mins === undefined ? 30 : parseStrictInt(item.duration_mins, 5, 480);
        if (dur === null) return jsonResp(req, 400, { error: "Invalid task duration_mins" });
        const cat = item.category === undefined ? "focus" : parseSlug(item.category);
        if (!cat) return jsonResp(req, 400, { error: "Invalid task category" });
        const notes = item.notes === undefined ? "" : cleanText(item.notes, 2000);
        if (notes === null) return jsonResp(req, 400, { error: "Invalid task notes" });
        const { data, error } = await sb
          .from("tempo_tasks")
          .insert({
            user_id: userId,
            title,
            done: false,
            priority: prio,
            duration_mins: dur,
            category: cat,
            recurrence: "none",
            mit: item.mit === true,
            notes,
            deleted: false,
          })
          .select(TASK_COLS)
          .single();
        if (error) return jsonResp(req, 500, { error: "Failed to add task in batch" });
        if (data) addedTasks.push(data);
      }

      const updatedTasks: unknown[] = [];
      for (const raw of updTasksRaw) {
        if (!raw || typeof raw !== "object" || Array.isArray(raw)) continue;
        const item = raw as Record<string, unknown>;
        if (typeof item.id !== "string" || !UUID_RE.test(item.id)) {
          return jsonResp(req, 400, { error: "Invalid task id in update_tasks" });
        }
        const patch: Record<string, unknown> = Object.create(null);
        if (item.title !== undefined) {
          const t = cleanText(item.title, 200);
          if (!t || !hasVisibleText(t)) return jsonResp(req, 400, { error: "Invalid task title" });
          patch.title = t;
        }
        if (typeof item.done === "boolean") patch.done = item.done;
        if (typeof item.mit === "boolean") patch.mit = item.mit;
        if (item.priority !== undefined) {
          const pr = cleanText(item.priority, 4);
          if (!pr || !VALID_PRIORITIES.has(pr)) return jsonResp(req, 400, { error: "Invalid task priority" });
          patch.priority = pr;
        }
        if (item.duration_mins !== undefined) {
          const dur = parseStrictInt(item.duration_mins, 5, 480);
          if (dur === null) return jsonResp(req, 400, { error: "Invalid task duration_mins" });
          patch.duration_mins = dur;
        }
        if (Object.keys(patch).length === 0) continue;
        const { data, error } = await sb
          .from("tempo_tasks")
          .update(patch)
          .eq("user_id", userId)
          .eq("id", item.id)
          .eq("deleted", false)
          .select(TASK_COLS)
          .maybeSingle();
        if (error) return jsonResp(req, 500, { error: "Failed to update task in batch" });
        if (data) updatedTasks.push(data);
      }

      const deletedEventIds: string[] = [];
      for (const id of delEventIds) {
        if (typeof id !== "string" || !UUID_RE.test(id)) continue;
        const { error } = await sb.from("tempo_events").update({ deleted: true }).eq("user_id", userId).eq("id", id);
        if (!error) deletedEventIds.push(id);
      }
      const deletedTaskIds: string[] = [];
      for (const id of delTaskIds) {
        if (typeof id !== "string" || !UUID_RE.test(id)) continue;
        const { error } = await sb.from("tempo_tasks").update({ deleted: true }).eq("user_id", userId).eq("id", id);
        if (!error) deletedTaskIds.push(id);
      }

      return jsonResp(req, 200, {
        applied: {
          added_events: addedEvents,
          updated_events: updatedEvents,
          added_tasks: addedTasks,
          updated_tasks: updatedTasks,
          deleted_event_ids: deletedEventIds,
          deleted_task_ids: deletedTaskIds,
        },
      });
    }

    default:
      return jsonResp(req, 400, {
        error: "Unsupported action",
        supported_actions: [
          "help",
          "list_events",
          "search_events",
          "get_event",
          "add_event",
          "bulk_add_events",
          "update_event",
          "reschedule_event",
          "split_event",
          "delete_event",
          "list_tasks",
          "add_task",
          "update_task",
          "toggle_task",
          "delete_task",
          "list_focus_logs",
          "log_focus",
          "delete_focus_log",
          "list_categories",
          "upsert_category",
          "delete_category",
          "list_reports",
          "create_report",
          "delete_report",
          "get_preferences",
          "update_preferences",
          "find_free_slots",
          "daily_summary",
          "read_all",
          "apply_schedule_plan",
        ],
      });
  }
}

if (import.meta.main) {
  Deno.serve(handleRequest);
}
