import { assertEquals, assertNotEquals } from "jsr:@std/assert@1";
import {
  cleanText,
  computeFreeSlotsForRange,
  escapeIlike,
  hasVisibleText,
  isValidCalendarDate,
  isValidIanaTz,
  parseColorHex,
  parseReminderMins,
  parseReminderMode,
  buildHelpPayload,
  parseDateYmd,
  parseIsoTimestamp,
  parseSlug,
  parseStrictInt,
} from "./index.ts";

Deno.test("hasVisibleText rejects invisible unicode, soft hyphens, and BiDi isolates", () => {
  assertEquals(hasVisibleText("Deep Work"), true);
  assertEquals(hasVisibleText("   \t\n "), false);
  assertEquals(hasVisibleText("\u200B\u200C\u200D\uFEFF"), false);
  assertEquals(hasVisibleText("\u00AD\u2066\u2067\u2068\u2069"), false);
  assertEquals(cleanText("  Hello  ", 10), "Hello");
  assertEquals(hasVisibleText("\u00AD\u2066"), false);
});

Deno.test("parseColorHex strictly validates #RRGGBB and rejects signs or short hex", () => {
  assertEquals(parseColorHex("#8b5cf6"), { ok: true, value: "#8B5CF6" });
  assertEquals(parseColorHex("#0EA5E9"), { ok: true, value: "#0EA5E9" });
  assertEquals(parseColorHex(""), { ok: true, value: null });
  assertEquals(parseColorHex(null), { ok: true, value: null });
  assertEquals(parseColorHex("#FFF"), { ok: false });
  assertEquals(parseColorHex("+12345"), { ok: false });
  assertEquals(parseColorHex("8B5CF6"), { ok: false });
  assertEquals(parseColorHex("#ZZZZZZ"), { ok: false });
});

Deno.test("parseSlug and parseStrictInt enforce strict bounds", () => {
  assertEquals(parseSlug("deep_work"), "deep_work");
  assertEquals(parseSlug("Deep Work"), null);
  assertEquals(parseSlug("study-2026"), "study-2026");
  assertEquals(parseSlug("!!!"), null);
  assertEquals(parseStrictInt("30", 1, 1440), 30);
  assertEquals(parseStrictInt(30, 1, 1440), 30);
  assertEquals(parseStrictInt("30abc", 1, 1440), null);
  assertEquals(parseStrictInt("30.5", 1, 1440), null);
  assertEquals(parseStrictInt(-1, 0, 100), null);
  assertEquals(parseStrictInt(1441, 1, 1440), null);
});

Deno.test("parseIsoTimestamp accepts 1-9 fractional digits, rejects invalid calendar dates & out-of-range years", () => {
  assertNotEquals(parseIsoTimestamp("2026-06-15T10:30:00Z"), null);
  assertNotEquals(parseIsoTimestamp("2026-06-15T10:30:00.123456Z"), null);
  assertNotEquals(parseIsoTimestamp("2026-06-15T10:30:00.123456789+05:30"), null);
  assertEquals(parseIsoTimestamp("2026-02-30T10:00:00Z"), null);
  assertEquals(parseIsoTimestamp("1969-12-31T23:59:59Z"), null);
  assertEquals(parseIsoTimestamp("2101-01-01T00:00:00Z"), null);
  assertEquals(parseIsoTimestamp("2026-06-15 10:30:00"), null);
});

Deno.test("isValidCalendarDate, parseDateYmd, isValidIanaTz, escapeIlike", () => {
  assertEquals(isValidCalendarDate(2024, 2, 29), true);
  assertEquals(isValidCalendarDate(2026, 2, 29), false);
  assertEquals(parseDateYmd("2026-12-29"), "2026-12-29");
  assertEquals(parseDateYmd("2026-02-30"), null);
  assertEquals(isValidIanaTz("Asia/Kolkata"), true);
  assertEquals(isValidIanaTz("Not/A_Zone"), false);
  assertEquals(escapeIlike("100%_test\\x"), "100\\%\\_test\\\\x");
});

Deno.test("computeFreeSlotsForRange finds free windows honoring bufferMins and busyIntervals", () => {
  const dayStartUtcMs = Date.parse("2026-12-29T08:00:00Z");
  const dayEndUtcMs = Date.parse("2026-12-29T13:00:00Z");
  const busyIntervals = [
    { startMs: Date.parse("2026-12-29T09:00:00Z"), endMs: Date.parse("2026-12-29T10:00:00Z") },
    { startMs: Date.parse("2026-12-29T10:30:00Z"), endMs: Date.parse("2026-12-29T11:30:00Z") },
  ];
  const slots = computeFreeSlotsForRange({
    dayStartUtcMs,
    dayEndUtcMs,
    busyIntervals,
    minDurationMins: 45,
    bufferMins: 10,
    limit: 10,
  });
  assertEquals(slots.length, 2);
  assertEquals(slots[0].duration_mins, 50);
  assertEquals(slots[1].duration_mins, 80);
});

Deno.test("parseReminderMins, parseReminderMode, and buildHelpPayload validate v4.3.0 alarm & discovery features", () => {
  assertEquals(parseReminderMins(undefined, 30), { ok: true, value: 30 });
  assertEquals(parseReminderMins(null), { ok: true, value: null });
  assertEquals(parseReminderMins("off"), { ok: true, value: null });
  assertEquals(parseReminderMins(15), { ok: true, value: 15 });
  assertEquals(parseReminderMins(10080), { ok: true, value: 10080 });
  assertEquals(parseReminderMins(-1), { ok: false });
  assertEquals(parseReminderMins(10081), { ok: false });

  assertEquals(parseReminderMode(undefined), { ok: true, value: "notification" });
  assertEquals(parseReminderMode("alarm"), { ok: true, value: "alarm" });
  assertEquals(parseReminderMode("ALARM"), { ok: true, value: "alarm" });
  assertEquals(parseReminderMode("siren"), { ok: false });

  const help = buildHelpPayload();
  assertEquals(help.version, "4.3.0");
  assertEquals(typeof help.actions.help, "object");
  assertEquals(typeof help.actions.add_event.params.reminder_mode, "string");
  assertEquals(typeof help.actions.split_event, "object");
});
