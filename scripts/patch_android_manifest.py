#!/usr/bin/env python3
import pathlib

m = pathlib.Path("android/app/src/main/AndroidManifest.xml")
txt = m.read_text(encoding="utf-8")

perms = (
    '    <uses-permission android:name="android.permission.INTERNET"/>\n'
    '    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>\n'
    '    <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM"/>\n'
    '    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>\n'
)
if "POST_NOTIFICATIONS" not in txt:
    txt = txt.replace("<application", perms + "    <application", 1)

deeplink = (
    '            <intent-filter>\n'
    '                <action android:name="android.intent.action.VIEW" />\n'
    '                <category android:name="android.intent.category.DEFAULT" />\n'
    '                <category android:name="android.intent.category.BROWSABLE" />\n'
    '                <data android:scheme="app.tempo.calendar" android:host="login-callback" />\n'
    '            </intent-filter>\n'
)
if "app.tempo.calendar" not in txt:
    txt = txt.replace("</activity>", deeplink + "        </activity>", 1)

m.write_text(txt, encoding="utf-8")
print("Patched AndroidManifest.xml")

g = pathlib.Path("android/app/build.gradle")
if g.exists():
    gt = g.read_text(encoding="utf-8")
    if "coreLibraryDesugaringEnabled" not in gt:
        gt = gt.replace("compileOptions {", "compileOptions {\n        coreLibraryDesugaringEnabled true", 1)
        gt += '\ndependencies {\n    coreLibraryDesugaring "com.android.tools:desugar_jdk_libs:2.0.3"\n}\n'
        g.write_text(gt, encoding="utf-8")
        print("Patched android/app/build.gradle for desugaring")
