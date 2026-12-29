#!/usr/bin/env python3
"""Patches Flutter's generated linux/my_application.cc to set the GTK window & dock icon."""
from pathlib import Path

p = Path("linux/my_application.cc")
if not p.exists():
    print("linux/my_application.cc not found; skipping Linux GTK icon patch.")
    raise SystemExit(0)

s = p.read_text(encoding="utf-8")
if "gtk_window_set_default_icon_name" in s:
    print("linux/my_application.cc already patched.")
    raise SystemExit(0)

target = "  gtk_widget_show(GTK_WIDGET(window));"
assert target in s, "Expected gtk_widget_show(GTK_WIDGET(window)); in linux/my_application.cc"

icon_snippet = """  gtk_window_set_default_icon_name("app.tempo.tempo_calendar");
  {
    g_autofree gchar* exe_path = g_file_read_link("/proc/self/exe", nullptr);
    if (exe_path != nullptr) {
      g_autofree gchar* exe_dir = g_path_get_dirname(exe_path);
      g_autofree gchar* icon_path = g_build_filename(exe_dir, "tempo_icon.png", nullptr);
      if (g_file_test(icon_path, G_FILE_TEST_EXISTS)) {
        gtk_window_set_icon_from_file(window, icon_path, nullptr);
      }
    }
  }
  gtk_widget_show(GTK_WIDGET(window));"""

p.write_text(s.replace(target, icon_snippet, 1), encoding="utf-8")
print("Patched linux/my_application.cc with GTK window & dock icon.")
