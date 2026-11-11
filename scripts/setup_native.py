#!/usr/bin/env python3
"""把 native/ 的原生錄製程式碼自動接進 flutter create 生成的平台工程。
用法: flutter create . 之後, 在專案根目錄跑 `python3 scripts/setup_native.py`
CI 和本機共用同一支腳本, 接法只有一份, 不會兩邊不一致。"""
import pathlib, shutil, sys

root = pathlib.Path(__file__).resolve().parent.parent
native = root / "native"

def fail(msg):
    print(f"[setup_native] {msg}"); sys.exit(1)

# ---------- Android ----------
kt_dir = root / "android/app/src/main/kotlin/com/example/emby_player"
if not kt_dir.exists():
    # 找實際的 MainActivity 位置 (套件名不同時)
    found = list((root / "android/app/src/main").rglob("MainActivity.kt"))
    if not found: fail("找不到 Android MainActivity.kt, 請先跑 flutter create .")
    kt_dir = found[0].parent
shutil.copy(native / "android/MainActivity.kt", kt_dir / "MainActivity.kt")
shutil.copy(native / "android/ScreenRecordService.kt", kt_dir / "ScreenRecordService.kt")
print(f"[setup_native] Android Kotlin 已複製到 {kt_dir}")

manifest_path = root / "android/app/src/main/AndroidManifest.xml"
manifest = manifest_path.read_text()
perms = """    <uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION"/>
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
    <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>
"""
if "FOREGROUND_SERVICE_MEDIA_PROJECTION" not in manifest:
    manifest = manifest.replace("<application", perms + "<application", 1)
service = """        <service
            android:name=".ScreenRecordService"
            android:exported="false"
            android:foregroundServiceType="mediaProjection"/>
    </application>"""
if "ScreenRecordService" not in manifest:
    manifest = manifest.replace("</application>", service, 1)
manifest_path.write_text(manifest)
print("[setup_native] AndroidManifest 已合併權限與 service")

# ---------- iOS ----------
runner = root / "ios/Runner"
if not runner.exists(): fail("找不到 ios/Runner, 請先跑 flutter create .")
# 把 ScreenRecorder 類別併進 AppDelegate.swift 一起送出,
# 這樣不用改 project.pbxproj 新增檔案參照, Xcode 直接編得到。
app_delegate = (native / "ios/AppDelegate.swift").read_text()
recorder = (native / "ios/ScreenRecorder.swift").read_text()
# 去掉 ScreenRecorder 重複的 import (AppDelegate 已有 Flutter/UIKit, 補上 ReplayKit/AVFoundation)
recorder_body = recorder
for line in ["import UIKit\n", "import ReplayKit\n", "import AVFoundation\n"]:
    recorder_body = recorder_body.replace(line, "")
combined = app_delegate.replace("import Flutter\n", "import Flutter\nimport ReplayKit\nimport AVFoundation\n")
combined += "\n// MARK: - ScreenRecorder (由 scripts/setup_native.py 併入)\n" + recorder_body
(runner / "AppDelegate.swift").write_text(combined)
print("[setup_native] iOS AppDelegate.swift 已寫入 (含 ScreenRecorder)")

plist_path = runner / "Info.plist"
# 用 plistlib 做結構化合併: 鍵必須落在頂層 dict。
# (v1.0.1 的教訓: 用字串 replace 第一個 </dict> 會把鍵塞進巢狀 dict,
#  編出來的 Info.plist 頂層沒有權限說明, iOS 請求相簿權限時直接閃退。)
import plistlib
with open(plist_path, "rb") as f:
    plist_data = plistlib.load(f)
desc = "把你在 Tobey Player 錄製的影片存到相簿"
plist_data["NSPhotoLibraryAddUsageDescription"] = desc
plist_data["NSPhotoLibraryUsageDescription"] = desc
with open(plist_path, "wb") as f:
    plistlib.dump(plist_data, f)
with open(plist_path, "rb") as f:
    check = plistlib.load(f)
assert check.get("NSPhotoLibraryAddUsageDescription") == desc, "Info.plist 合併驗證失敗"
assert check.get("NSPhotoLibraryUsageDescription") == desc, "Info.plist 合併驗證失敗"
print("[setup_native] Info.plist 已合併相簿說明 (頂層鍵驗證通過)")

# ---------- App 圖標 ----------
# ios/ 與 android/ 是 flutter create 現場生成的, 圖標切片的耐久副本放 native/appicon/,
# 這裡整樹覆蓋進生成結果 (iOS AppIcon.appiconset + Android mipmap-*)
icon_root = native / "appicon"
ios_icons_src = icon_root / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
ios_icons_dst = runner / "Assets.xcassets/AppIcon.appiconset"
if ios_icons_src.exists() and ios_icons_dst.parent.exists():
    if ios_icons_dst.exists(): shutil.rmtree(ios_icons_dst)
    shutil.copytree(ios_icons_src, ios_icons_dst)
    print("[setup_native] iOS AppIcon 已覆蓋")
android_res_src = icon_root / "android/app/src/main/res"
android_res_dst = root / "android/app/src/main/res"
if android_res_src.exists() and android_res_dst.exists():
    for density_dir in android_res_src.iterdir():
        target = android_res_dst / density_dir.name
        target.mkdir(parents=True, exist_ok=True)
        for f in density_dir.iterdir():
            shutil.copy(f, target / f.name)
    print("[setup_native] Android ic_launcher 已覆蓋")
print("[setup_native] 完成")
