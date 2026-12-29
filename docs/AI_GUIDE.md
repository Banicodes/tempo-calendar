# Tempo Calendar — AI Assistant Command Guide (`tempo-ai` v4.3.0)

Connect **Gemini, ChatGPT, Claude, Cursor, CLI scripts, or any AI agent** to your Tempo Calendar using a scoped personal AI token generated inside **Settings → Generate AI Assistant Token**.

---

## 1. Endpoint & Authentication

- **Endpoint:** `https://<YOUR_PROJECT_REF>.supabase.co/functions/v1/tempo-ai`
  *(Copy your exact URL from **Settings → Copy AI Endpoint URL** inside the app.)*
- **Headers:**
  ```http
  Authorization: Bearer <YOUR_TEMPO_AI_TOKEN>
  Content-Type: application/json
  ```
- **Scopes:** Tokens are scoped to any combination of `read`, `write`, and `delete`, with optional expiration and 60 req/min rate limiting.
- **Auto-Discovery:** Any AI agent with a `read` token can send `{"action": "help"}` to retrieve the full live JSON schema of every supported action and parameter.

---

## 2. Quick Snapshot (`GET`)

Send an authenticated `GET` request to fetch events, tasks, focus logs, custom categories, reports, and user preferences in one call:

```bash
curl -H "Authorization: Bearer $TEMPO_TOKEN" \
  "https://<YOUR_PROJECT_REF>.supabase.co/functions/v1/tempo-ai?limit=100&offset=0"
```

---

## 3. All 30 `POST` Actions

Every `POST` request takes a JSON object with `"action"` plus parameters.

### Discovery (`read`)
| Action | Parameters | Purpose |
|---|---|---|
| `help` (or `capabilities`) | *(none)* | Returns machine-readable JSON schema of all actions, scopes, and fields. |

### Events (`read` / `write` / `delete`)
| Action | Scope | Parameters |
|---|---|---|
| `list_events` | `read` | `from?` (ISO), `to?` (ISO), `category?` (slug), `limit?` (1–200), `offset?` |
| `search_events` | `read` | `query` (required), `limit?` |
| `get_event` | `read` | `id` (UUID) |
| `add_event` | `write` | `title`, `start_at` (ISO), `end_at` (ISO), `tz?` (IANA, default `UTC`), `category?` (slug, default `focus`), `color_hex?` (`#RRGGBB` or `null`), `location?`, `notes?`, `recurrence?` (`none\|daily\|weekly\|weekdays\|monthly`), `reminder_mins?` (`0..10080` or `null` for off, default `30`), `reminder_mode?` (`notification\|alarm`, default `notification`), `is_all_day?` (bool), `completed?` (bool) |
| `bulk_add_events` | `write` | `events`: array of 1–50 `add_event` objects |
| `update_event` | `write` | `id` (UUID) + any `add_event` fields to change |
| `reschedule_event` | `write` | `id` (UUID), `start_at` (ISO), `end_at?` (ISO — preserves duration if omitted) |
| `split_event` | `write` | `id` (UUID), `break_mins?` (`0..120`, default `0`), `split_at?` (ISO), `first_title?`, `second_title?` (preserves color, reminder & alarm mode) |
| `delete_event` | `delete` | `id` (UUID) |

### Tasks (`read` / `write` / `delete`)
| Action | Scope | Parameters |
|---|---|---|
| `list_tasks` | `read` | `done?` (bool), `priority?` (`P1\|P2\|P3\|P4`), `mit?` (bool), `category?`, `limit?`, `offset?` |
| `add_task` | `write` | `title`, `priority?` (`P1..P4`, default `P2`), `duration_mins?` (`5..480`, default `30`), `category?`, `recurrence?` (`none\|daily\|weekly`), `mit?` (bool), `notes?` |
| `update_task` | `write` | `id` (UUID) + any `add_task` fields or `done` (bool) |
| `toggle_task` | `write` | `id` (UUID) |
| `delete_task` | `delete` | `id` (UUID) |

### Focus Logs (`read` / `write` / `delete`)
| Action | Scope | Parameters |
|---|---|---|
| `list_focus_logs` | `read` | `from?` (`YYYY-MM-DD`), `to?` (`YYYY-MM-DD`), `category?`, `mode?` |
| `log_focus` | `write` | `title`, `minutes` (`1..720`), `logged_date?` (`YYYY-MM-DD`), `category?`, `mode?` (`pomodoro\|stopwatch\|deep_work\|manual`) |
| `delete_focus_log` | `delete` | `id` (UUID) |

### Custom Categories & Colors (`read` / `write` / `delete`)
| Action | Scope | Parameters |
|---|---|---|
| `list_categories` | `read` | *(none)* |
| `upsert_category` | `write` | `id` (slug, e.g. `gym`), `label` (display name), `color_hex` (`#RRGGBB`) |
| `delete_category` | `delete` | `id` (slug) |

### Reports & Preferences (`read` / `write` / `delete`)
| Action | Scope | Parameters |
|---|---|---|
| `list_reports` | `read` | *(none)* |
| `create_report` | `write` | `title`, `config` (JSON object) |
| `delete_report` | `delete` | `id` (UUID) |
| `get_preferences` | `read` | *(none)* |
| `update_preferences` | `write` | `tz?` (IANA), `wake_minute?` (`0..1439`), `sleep_minute?` (`0..1439`), `buffer_mins?` (`0..120`) |

### Smart Planning Helpers (`read`)
| Action | Scope | Parameters |
|---|---|---|
| `find_free_slots` | `read` | `date` (`YYYY-MM-DD`), `duration_mins?` (default `60`), `buffer_mins?` (default from prefs), `tz?` |
| `daily_summary` (alias `day_briefing`) | `read` | `date?` (`YYYY-MM-DD`), `tz?` |
| `read_all` (alias `export_context`) | `read` | `days?` (`1..30`, default `7`), `tz?`, `min_free_mins?` (`15..240`, default `30`), `include_done_tasks?` (bool) — returns all tasks, upcoming events, and daily free slots in one AI-ready payload |
| `apply_schedule_plan` (alias `batch_apply`) | `write` (+`delete` if deleting) | `add_events?`, `update_events?`, `add_tasks?`, `update_tasks?`, `delete_event_ids?`, `delete_task_ids?` — applies an entire AI-generated schedule update in one call |

---

## 4. Example Requests

### Schedule an Event with a 30-Min Alarm & Custom Hex Color
```bash
curl -X POST "$TEMPO_URL" \
  -H "Authorization: Bearer $TEMPO_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "action": "add_event",
    "title": "Flight Check-in",
    "start_at": "2026-12-30T07:00:00+05:30",
    "end_at": "2026-12-30T07:30:00+05:30",
    "tz": "Asia/Kolkata",
    "category": "personal",
    "color_hex": "#EC4899",
    "reminder_mins": 30,
    "reminder_mode": "alarm"
  }'
```

### Split a Long Deep-Work Block with a 10-Minute Break
```bash
curl -X POST "$TEMPO_URL" \
  -H "Authorization: Bearer $TEMPO_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "action": "split_event",
    "id": "<EVENT_UUID>",
    "break_mins": 10
  }'
```

### Ask the Endpoint for Its Own Full Schema
```bash
curl -X POST "$TEMPO_URL" \
  -H "Authorization: Bearer $TEMPO_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"action": "help"}'
```

### Read All Tasks, Events & Free Slots in One Command (Paste to AI)
```bash
curl -sS -X POST "$TEMPO_URL" \
  -H "Authorization: Bearer $TEMPO_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"action": "read_all", "days": 7}'
```

### Apply an Entire AI-Scheduled Plan in One Command
```bash
curl -sS -X POST "$TEMPO_URL" \
  -H "Authorization: Bearer $TEMPO_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "action": "apply_schedule_plan",
    "add_events": [
      {
        "title": "Deep Study: Algorithms",
        "start_at": "2026-12-30T14:00:00+05:30",
        "end_at": "2026-12-30T15:30:00+05:30",
        "tz": "Asia/Kolkata",
        "category": "study",
        "reminder_mins": 30,
        "reminder_mode": "notification"
      }
    ],
    "update_tasks": [
      { "id": "<TASK_UUID>", "mit": true }
    ]
  }'
```
