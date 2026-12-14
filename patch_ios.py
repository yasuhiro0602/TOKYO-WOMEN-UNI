#!/usr/bin/env python3
"""Apply Tokyo Women's native settings to the Capacitor-generated iOS project.

Built from mikata-flight-checklist, not copied from a sibling university.
plist edits go through plistlib with explicit UTF-8 (never PowerShell
text round-trips — they corrupt Japanese plist strings).
Idempotent: safe to re-run.
"""
import plistlib
import re
from pathlib import Path

APP = Path(__file__).parent / "native/ios/App/App"
PBX = Path(__file__).parent / "native/ios/App/App.xcodeproj/project.pbxproj"

WHEN_IN_USE = ("授業の出席判定とキャンパスマップでの現在地・建物表示のために"
               "位置情報を使います。位置情報がサーバーに送られたり、"
               "保存されたりすることはありません。")
ALWAYS = ("アプリを閉じている間も、キャンパスに着いたタイミングで出席記録を"
          "サポートするために位置情報を使います。位置情報がサーバーに"
          "送られたり、保存されたりすることはありません。")
CAMERA = "友だち追加のQRコードを読み取るためにカメラを使用します。"

# --- Info.plist -------------------------------------------------------------
plist_path = APP / "Info.plist"
with plist_path.open("rb") as fh:
    info = plistlib.load(fh)
info["CFBundleDisplayName"] = "東女生のミカタ"
info["CFBundleDevelopmentRegion"] = "ja"
info["CFBundleLocalizations"] = ["ja", "en"]
info["NSLocationWhenInUseUsageDescription"] = WHEN_IN_USE
info["NSLocationAlwaysAndWhenInUseUsageDescription"] = ALWAYS
info["NSCameraUsageDescription"] = CAMERA
# Geofence wake-up needs the location background mode. No push:
# server push is abolished series-wide, so no remote-notification and
# no aps-environment entitlement.
info["UIBackgroundModes"] = ["location"]
# CFBundleURLTypes (REVERSED_CLIENT_ID) is added AFTER Firebase iOS app
# registration, from the real GoogleService-Info.plist. Never invent it.
info.pop("CFBundleURLTypes", None)
with plist_path.open("wb") as fh:
    plistlib.dump(info, fh, fmt=plistlib.FMT_XML, sort_keys=False)
# Re-parse to prove the Japanese strings survived as UTF-8.
with plist_path.open("rb") as fh:
    check = plistlib.load(fh)
assert check["CFBundleDisplayName"] == "東女生のミカタ"
assert check["NSLocationWhenInUseUsageDescription"] == WHEN_IN_USE
print("Info.plist patched + re-parsed OK")

# --- App.entitlements -------------------------------------------------------
ent = {"com.apple.developer.applesignin": ["Default"]}
with (APP / "App.entitlements").open("wb") as fh:
    plistlib.dump(ent, fh, fmt=plistlib.FMT_XML)
print("App.entitlements written (applesignin only, no aps-environment)")

# --- ja.lproj/InfoPlist.strings --------------------------------------------
ja = APP / "ja.lproj"
ja.mkdir(exist_ok=True)
(ja / "InfoPlist.strings").write_text(
    "/* InfoPlist.strings — permission dialog text (ja) */\n"
    f'"CFBundleDisplayName" = "東女生のミカタ";\n'
    f'"NSLocationWhenInUseUsageDescription" = "{WHEN_IN_USE}";\n'
    f'"NSLocationAlwaysAndWhenInUseUsageDescription" = "{ALWAYS}";\n'
    f'"NSCameraUsageDescription" = "{CAMERA}";\n',
    encoding="utf-8")
print("ja.lproj/InfoPlist.strings written")

# --- project.pbxproj --------------------------------------------------------
text = PBX.read_text(encoding="utf-8")

# developmentRegion + knownRegions -> ja (permission dialogs in Japanese;
# English dialogs were the 2026-12-13 four-university bug).
text = text.replace("developmentRegion = en;", "developmentRegion = ja;")
text = text.replace("knownRegions = (\n\t\t\t\ten,\n\t\t\t\tBase,\n\t\t\t);",
                    "knownRegions = (\n\t\t\t\tja,\n\t\t\t\ten,\n\t\t\t\tBase,\n\t\t\t);")

# Register ja.lproj/InfoPlist.strings (file ref + App group child).
JA_ID = "7A11CE000000000000000001"
if JA_ID not in text:
    text = text.replace(
        "/* End PBXFileReference section */",
        f'\t\t{JA_ID} /* ja */ = {{isa = PBXFileReference; '
        'lastKnownFileType = text.plist.strings; name = ja; '
        'path = ja.lproj/InfoPlist.strings; sourceTree = "<group>"; };\n'
        "/* End PBXFileReference section */")
    # App group: insert after Info.plist child line if present, else
    # after the AppDelegate.swift child.
    m = re.search(r"(\t\t\t\t504EC3131FED79650016851F /\* Info\.plist \*/,\n)", text)
    if m:
        text = text[:m.end()] + f"\t\t\t\t{JA_ID} /* ja */,\n" + text[m.end():]

# Entitlements on both App-target configurations.
if "CODE_SIGN_ENTITLEMENTS" not in text:
    text = text.replace("\t\t\t\tCODE_SIGN_STYLE = Automatic;\n",
                        "\t\t\t\tCODE_SIGN_ENTITLEMENTS = App/App.entitlements;\n"
                        "\t\t\t\tCODE_SIGN_STYLE = Automatic;\n")

# Release signing: manual, scoped to the App target only (never pass
# signing as xcodebuild overrides — SPM targets reject profiles, exit 65).
# Team is the series Apple Developer team; the provisioning profile for
# com.tokyowomens.mikata does not exist yet and must be created by the
# account owner with exactly this name (or update both places).
release_old = """			ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = App/App.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				INFOPLIST_FILE = App/Info.plist;"""
release_new = """			ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = App/App.entitlements;
				CODE_SIGN_IDENTITY = "Apple Distribution";
				CODE_SIGN_STYLE = Manual;
				CURRENT_PROJECT_VERSION = 1;
				DEVELOPMENT_TEAM = 58RP7QNSTN;
				INFOPLIST_FILE = App/Info.plist;"""
if release_old in text:
    # Only the second occurrence is Release (Debug comes first).
    first = text.find(release_old)
    second = text.find(release_old, first + 1)
    if second != -1:
        text = text[:second] + release_new + text[second + len(release_old):]
        # Add profile specifier inside that Release block.
        anchor = "\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.tokyowomens.mikata;\n"
        pos = text.find(anchor, second)
        text = (text[:pos + len(anchor)]
                + '\t\t\t\tPROVISIONING_PROFILE_SPECIFIER = '
                  '"Tokyo Womens Mikata App Store";\n'
                + text[pos + len(anchor):])

PBX.write_text(text, encoding="utf-8")
print("project.pbxproj patched")
