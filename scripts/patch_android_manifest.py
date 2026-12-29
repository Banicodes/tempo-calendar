#!/usr/bin/env python3
import pathlib
import re

m = pathlib.Path("android/app/src/main/AndroidManifest.xml")
txt = m.read_text(encoding="utf-8")
# Strip XML comments so checks AND replacements never match commented-out tags
txt = re.sub(r"<!--.*?-->", "", txt, flags=re.DOTALL)
uncommented = txt

required_perms = [
    "android.permission.INTERNET",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.SCHEDULE_EXACT_ALARM",
    "android.permission.RECEIVE_BOOT_COMPLETED",
]
perms_to_add = "".join(
    f'    <uses-permission android:name="{p}"/>\n'
    for p in required_perms
    if p not in uncommented
)
if perms_to_add:
    assert "<application" in uncommented, "Missing <application> tag in AndroidManifest.xml"
    txt = txt.replace("<application", perms_to_add + "    <application", 1)

if "android:allowBackup=" not in uncommented:
    txt = txt.replace("<application", '<application android:allowBackup="false"', 1)

assert 'android:exported="true"' in uncommented, 'MainActivity must declare android:exported="true"'
assert (
    'android:launchMode="singleTop"' in uncommented
    or 'android:launchMode="singleTask"' in uncommented
), "MainActivity must declare singleTop/singleTask launchMode"

deeplink = (
    '            <intent-filter>\n'
    '                <action android:name="android.intent.action.VIEW" />\n'
    '                <category android:name="android.intent.category.DEFAULT" />\n'
    '                <category android:name="android.intent.category.BROWSABLE" />\n'
    '                <data android:scheme="app.tempo.calendar" android:host="login-callback" />\n'
    '            </intent-filter>\n'
)
if "app.tempo.calendar" not in uncommented:
    assert "</activity>" in uncommented, "Missing </activity> tag"
    txt = txt.replace("</activity>", deeplink + "        </activity>", 1)

receivers = (
    '        <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver" />\n'
    '        <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">\n'
    '            <intent-filter>\n'
    '                <action android:name="android.intent.action.BOOT_COMPLETED"/>\n'
    '                <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>\n'
    '                <action android:name="android.intent.action.QUICKBOOT_POWERON"/>\n'
    '                <action android:name="com.htc.intent.action.QUICKBOOT_POWERON"/>\n'
    '            </intent-filter>\n'
    '        </receiver>\n'
)
if "ScheduledNotificationBootReceiver" not in uncommented:
    assert "</application>" in uncommented, "Missing </application> tag"
    txt = txt.replace("</application>", receivers + "    </application>", 1)

m.write_text(txt, encoding="utf-8")
print("Patched AndroidManifest.xml (permissions, allowBackup=false, deep-link, boot receivers)")

g = pathlib.Path("android/app/build.gradle")
assert g.exists(), "Expected android/app/build.gradle"
gt = g.read_text(encoding="utf-8")
if "coreLibraryDesugaringEnabled" not in gt:
    assert "compileOptions {" in gt, "Missing compileOptions { in android/app/build.gradle"
    gt = gt.replace("compileOptions {", "compileOptions {\n        coreLibraryDesugaringEnabled true", 1)
    gt += '\ndependencies {\n    coreLibraryDesugaring "com.android.tools:desugar_jdk_libs:2.0.4"\n}\n'

kp = pathlib.Path("android/key.properties")
if kp.exists() and "signingConfigs.release" not in gt:
    signing_block = """
def keystoreProperties = new Properties()
def keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    new java.io.InputStreamReader(new java.io.FileInputStream(keystorePropertiesFile), "UTF-8").withCloseable { reader ->
        keystoreProperties.load(reader)
    }
}
"""
    assert "\nandroid {" in gt, "Missing android { block in android/app/build.gradle"
    gt = gt.replace("\nandroid {", signing_block + "\nandroid {", 1)
    release_signing = """    signingConfigs {
        release {
            keyAlias keystoreProperties['keyAlias']
            keyPassword keystoreProperties['keyPassword']
            if (keystoreProperties['storeFile']) {
                storeFile file(keystoreProperties['storeFile'])
            }
            storePassword keystoreProperties['storePassword']
        }
    }
    buildTypes {"""
    assert "    buildTypes {" in gt, "Missing indented buildTypes { block in android/app/build.gradle"
    gt = gt.replace("    buildTypes {", release_signing, 1)
    gt = gt.replace("signingConfig = signingConfigs.debug", "signingConfig = signingConfigs.release", 1)
    gt = gt.replace("signingConfig signingConfigs.debug", "signingConfig signingConfigs.release", 1)
    assert (
        "signingConfig = signingConfigs.release" in gt
        or "signingConfig signingConfigs.release" in gt
    ), "Failed to switch release buildType to signingConfigs.release"
    print("Configured release signing in android/app/build.gradle")

g.write_text(gt, encoding="utf-8")
print("Patched android/app/build.gradle")

icon_src = pathlib.Path("assets/icon/tempo_icon.png")
if icon_src.exists():
    try:
        from PIL import Image
        densities = {
            "mipmap-mdpi": 48,
            "mipmap-hdpi": 72,
            "mipmap-xhdpi": 96,
            "mipmap-xxhdpi": 144,
            "mipmap-xxxhdpi": 192,
        }
        with Image.open(icon_src) as im:
            rgba = im.convert("RGBA")
            for folder, px in densities.items():
                dest = pathlib.Path("android/app/src/main/res") / folder / "ic_launcher.png"
                if dest.parent.exists():
                    rgba.resize((px, px), Image.Resampling.LANCZOS).save(dest, optimize=True)
        print("Installed Tempo launcher icons into android/app/src/main/res/mipmap-*")
    except Exception as exc:
        print(f"Skipping Android icon resize (Pillow unavailable): {exc}")
