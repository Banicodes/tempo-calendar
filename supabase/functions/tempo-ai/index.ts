// Deploy with: supabase functions deploy tempo-ai --no-verify-jwt
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

async function sha256Hex(input: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(input));
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response(null, {
      headers: {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Headers": "authorization, content-type",
        "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
      },
    });
  }

  const auth = req.headers.get("Authorization") || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!token.startsWith("tempo_")) {
    return json({ error: "Missing or invalid Tempo AI token (expected Bearer tempo_...)" }, 401);
  }

  const admin = createClient(SUPABASE_URL, SERVICE_KEY);
  const hash = await sha256Hex(token);
  const { data: tokRow, error: tokErr } = await admin
    .from("tempo_api_tokens")
    .select("id, user_id")
    .eq("token_hash", hash)
    .eq("revoked", false)
    .maybeSingle();

  if (tokErr || !tokRow) {
    return json({ error: "Invalid or revoked token" }, 401);
  }

  const userId = tokRow.user_id;
  await admin.from("tempo_api_tokens").update({ last_used_at: new Date().toISOString() }).eq("id", tokRow.id);

  if (req.method === "GET") {
    const [events, tasks, focusLogs] = await Promise.all([
      admin.from("tempo_events").select("*").eq("user_id", userId).eq("deleted", false).order("start_at"),
      admin.from("tempo_tasks").select("*").eq("user_id", userId).eq("deleted", false).order("updated_at", { ascending: false }),
      admin.from("tempo_focus_logs").select("*").eq("user_id", userId).eq("deleted", false).order("logged_date", { ascending: false }),
    ]);
    return json({ events: events.data ?? [], tasks: tasks.data ?? [], focus_logs: focusLogs.data ?? [] });
  }

  if (req.method === "POST") {
    const body = await req.json().catch(() => ({}));
    const action = body.action as string;

    if (action === "add_event") {
      const { data, error } = await admin.from("tempo_events").insert({
        user_id: userId,
        title: String(body.title ?? "Untitled"),
        start_at: body.start_at,
        end_at: body.end_at,
        tz: body.tz ?? "UTC",
        category: body.category ?? "focus",
        location: body.location ?? "",
        notes: body.notes ?? "",
        recurrence: body.recurrence ?? "none",
      }).select().single();
      return error ? json({ error: error.message }, 400) : json({ ok: true, event: data }, 201);
    }

    if (action === "add_task") {
      const { data, error } = await admin.from("tempo_tasks").insert({
        user_id: userId,
        title: String(body.title ?? "Untitled Task"),
        duration_mins: Number(body.duration_mins ?? 30),
        category: body.category ?? "focus",
        priority: body.priority ?? "P2",
        recurrence: body.recurrence ?? "none",
      }).select().single();
      return error ? json({ error: error.message }, 400) : json({ ok: true, task: data }, 201);
    }

    if (action === "toggle_task") {
      const { error } = await admin.from("tempo_tasks")
        .update({ done: Boolean(body.done) })
        .eq("id", body.id)
        .eq("user_id", userId);
      return error ? json({ error: error.message }, 400) : json({ ok: true });
    }

    if (action === "delete_task") {
      const { error } = await admin.from("tempo_tasks")
        .update({ deleted: true })
        .eq("id", body.id)
        .eq("user_id", userId);
      return error ? json({ error: error.message }, 400) : json({ ok: true });
    }

    if (action === "delete_event") {
      const { error } = await admin.from("tempo_events")
        .update({ deleted: true })
        .eq("id", body.id)
        .eq("user_id", userId);
      return error ? json({ error: error.message }, 400) : json({ ok: true });
    }

    if (action === "log_focus") {
      const { data, error } = await admin.from("tempo_focus_logs").insert({
        user_id: userId,
        title: String(body.title ?? "Focus Session"),
        minutes: Number(body.minutes ?? 25),
        category: body.category ?? "focus",
        mode: body.mode ?? "ai",
      }).select().single();
      return error ? json({ error: error.message }, 400) : json({ ok: true, log: data }, 201);
    }

    return json({ error: `Unknown action: ${action}` }, 400);
  }

  return json({ error: "Method not allowed" }, 405);
});
