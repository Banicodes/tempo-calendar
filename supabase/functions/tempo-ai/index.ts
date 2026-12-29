// Tempo Calendar v4.0.2 — Personal AI Assistant API (Supabase Edge Function)
// Deploy: npx supabase functions deploy tempo-ai --no-verify-jwt --use-api

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL");
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const ALLOWED_ORIGIN = Deno.env.get("ALLOWED_ORIGIN") ?? "*";

if (!SUPABASE_URL || !SERVICE_KEY) {
  throw new Error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY");
}

const admin = createClient(SUPABASE_URL, SERVICE_KEY, {
  auth: { persistSession: false, autoRefreshToken: false },
});

const MAX_BODY_BYTES = 64 * 1024;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TOKEN_RE = /^Bearer\s+(tempo_[A-Za-z0-9_-]{16,128})$/i;
const PRIORITIES = new Set(["P1", "P2", "P3", "P4"]);

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": ALLOWED_ORIGIN,
  "Access-Control-Allow-Headers": "authorization, content-type, x-client-info, apikey",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Max-Age": "86400",
};

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", ...CORS_HEADERS },
  });
}

async function sha256Hex(input: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(input));
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function asTrimmedString(v: unknown, maxLen: number, fallback = ""): string | null {
  if (v === undefined || v === null) return fallback;
  if (typeof v !== "string") return null;
  const s = v.trim();
  if (s.length > maxLen) return null;
  return s;
}

function asIntInRange(v: unknown, min: number, max: number, fallback: number): number | null {
  if (v === undefined || v === null) return fallback;
  if (typeof v !== "number" || !Number.isInteger(v) || v < min || v > max) return null;
  return v;
}

Deno.serve(async (req) => {
  try {
    if (req.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const authHeader = req.headers.get("authorization") ?? "";
    const match = authHeader.match(TOKEN_RE);
    if (!match) {
      return json({ error: "Missing or invalid Tempo AI token" }, 401);
    }

    const hash = await sha256Hex(match[1]);
    const { data: tok, error: tokErr } = await admin
      .from("tempo_api_tokens")
      .select("id, user_id")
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

    const userId = tok.user_id as string;
    const { error: touchErr } = await admin
      .from("tempo_api_tokens")
      .update({ last_used_at: new Date().toISOString() })
      .eq("id", tok.id)
      .eq("user_id", userId);
    if (touchErr) console.error("last_used_at update failed", touchErr);

    if (req.method === "GET") {
      const url = new URL(req.url);
      const rawLimit = Number(url.searchParams.get("limit") ?? 100);
      const limit = Number.isInteger(rawLimit) && rawLimit >= 1 ? Math.min(rawLimit, 200) : 100;

      const [events, tasks, focusLogs] = await Promise.all([
        admin.from("tempo_events").select("id,title,start_at,end_at,tz,category,location,notes,recurrence,updated_at").eq("user_id", userId).eq("deleted", false).order("start_at").limit(limit),
        admin.from("tempo_tasks").select("id,title,duration_mins,category,priority,recurrence,streak,mit,done,updated_at").eq("user_id", userId).eq("deleted", false).order("updated_at", { ascending: false }).limit(limit),
        admin.from("tempo_focus_logs").select("id,title,logged_date,minutes,category,mode,pomodoros,updated_at").eq("user_id", userId).eq("deleted", false).order("logged_date", { ascending: false }).limit(limit),
      ]);

      const readErr = events.error || tasks.error || focusLogs.error;
      if (readErr) {
        console.error("GET read error", readErr);
        return json({ error: "Failed to read calendar data" }, 500);
      }

      return json({
        events: events.data ?? [],
        tasks: tasks.data ?? [],
        focus_logs: focusLogs.data ?? [],
      });
    }

    if (req.method === "POST") {
      const contentLen = Number(req.headers.get("content-length") ?? 0);
      if (contentLen > MAX_BODY_BYTES) {
        return json({ error: "Payload too large" }, 413);
      }
      const raw = await req.text();
      if (new TextEncoder().encode(raw).length > MAX_BODY_BYTES) {
        return json({ error: "Payload too large" }, 413);
      }

      let body: Record<string, unknown>;
      try {
        const parsed = JSON.parse(raw);
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
          return json({ error: "Request body must be a JSON object" }, 400);
        }
        body = parsed as Record<string, unknown>;
      } catch {
        return json({ error: "Invalid JSON body" }, 400);
      }

      const action = typeof body.action === "string" ? body.action : "";

      if (action === "add_event") {
        const title = asTrimmedString(body.title, 300);
        const startAt = asTrimmedString(body.start_at, 64);
        const endAt = asTrimmedString(body.end_at, 64);
        const tz = asTrimmedString(body.tz, 64, "UTC");
        const category = asTrimmedString(body.category, 40, "focus");
        const location = asTrimmedString(body.location, 200, "");
        const notes = asTrimmedString(body.notes, 4000, "");
        const recurrence = asTrimmedString(body.recurrence, 40, "none");

        if (!title || !startAt || !endAt || tz === null || category === null || location === null || notes === null || recurrence === null) {
          return json({ error: "Invalid event fields" }, 400);
        }
        const sMs = Date.parse(startAt);
        const eMs = Date.parse(endAt);
        if (Number.isNaN(sMs) || Number.isNaN(eMs) || eMs < sMs) {
          return json({ error: "Invalid start_at/end_at timestamps" }, 400);
        }

        const { data, error } = await admin.from("tempo_events").insert({
          user_id: userId,
          title,
          start_at: new Date(sMs).toISOString(),
          end_at: new Date(eMs).toISOString(),
          tz,
          category,
          location,
          notes,
          recurrence,
        }).select("id,title,start_at,end_at,tz,category,location,notes,recurrence").single();
        if (error) {
          console.error("add_event error", error);
          return json({ error: "Failed to create event" }, 500);
        }
        return json({ ok: true, event: data }, 201);
      }

      if (action === "add_task") {
        const title = asTrimmedString(body.title, 300);
        const category = asTrimmedString(body.category, 40, "focus");
        const priority = asTrimmedString(body.priority, 4, "P2");
        const recurrence = asTrimmedString(body.recurrence, 40, "none");
        const mins = asIntInRange(body.duration_mins, 1, 1440, 30);

        if (!title || category === null || !priority || !PRIORITIES.has(priority) || recurrence === null || mins === null) {
          return json({ error: "Invalid task fields" }, 400);
        }

        const { data, error } = await admin.from("tempo_tasks").insert({
          user_id: userId,
          title,
          duration_mins: mins,
          category,
          priority,
          recurrence,
        }).select("id,title,duration_mins,category,priority,recurrence,done").single();
        if (error) {
          console.error("add_task error", error);
          return json({ error: "Failed to create task" }, 500);
        }
        return json({ ok: true, task: data }, 201);
      }

      if (action === "toggle_task") {
        if (typeof body.id !== "string" || !UUID_RE.test(body.id) || typeof body.done !== "boolean") {
          return json({ error: "Invalid id or done boolean" }, 400);
        }
        const { data, error } = await admin
          .from("tempo_tasks")
          .update({ done: body.done })
          .eq("id", body.id)
          .eq("user_id", userId)
          .eq("deleted", false)
          .select("id");
        if (error) {
          console.error("toggle_task error", error);
          return json({ error: "Failed to update task" }, 500);
        }
        if (!data?.length) return json({ error: "Task not found" }, 404);
        return json({ ok: true });
      }

      if (action === "delete_task") {
        if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
          return json({ error: "Invalid task id" }, 400);
        }
        const { data, error } = await admin
          .from("tempo_tasks")
          .update({ deleted: true })
          .eq("id", body.id)
          .eq("user_id", userId)
          .eq("deleted", false)
          .select("id");
        if (error) {
          console.error("delete_task error", error);
          return json({ error: "Failed to delete task" }, 500);
        }
        if (!data?.length) return json({ error: "Task not found" }, 404);
        return json({ ok: true });
      }

      if (action === "delete_event") {
        if (typeof body.id !== "string" || !UUID_RE.test(body.id)) {
          return json({ error: "Invalid event id" }, 400);
        }
        const { data, error } = await admin
          .from("tempo_events")
          .update({ deleted: true })
          .eq("id", body.id)
          .eq("user_id", userId)
          .eq("deleted", false)
          .select("id");
        if (error) {
          console.error("delete_event error", error);
          return json({ error: "Failed to delete event" }, 500);
        }
        if (!data?.length) return json({ error: "Event not found" }, 404);
        return json({ ok: true });
      }

      if (action === "log_focus") {
        const title = asTrimmedString(body.title, 300, "Focus Session");
        const category = asTrimmedString(body.category, 40, "focus");
        const mode = asTrimmedString(body.mode, 40, "pomodoro");
        const minutes = asIntInRange(body.minutes, 1, 1440, 25);
        const pomodoros = asIntInRange(body.pomodoros, 0, 100, 1);

        if (!title || category === null || mode === null || minutes === null || pomodoros === null) {
          return json({ error: "Invalid focus log fields" }, 400);
        }

        const { data, error } = await admin.from("tempo_focus_logs").insert({
          user_id: userId,
          title,
          minutes,
          category,
          mode,
          pomodoros,
        }).select("id,title,logged_date,minutes,category,mode,pomodoros").single();
        if (error) {
          console.error("log_focus error", error);
          return json({ error: "Failed to log focus" }, 500);
        }
        return json({ ok: true, focus_log: data }, 201);
      }

      return json({ error: "Unknown action" }, 400);
    }

    return json({ error: "Method not allowed" }, 405);
  } catch (err) {
    console.error("unhandled tempo-ai error", err);
    return json({ error: "Internal server error" }, 500);
  }
});
