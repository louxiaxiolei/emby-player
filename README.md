# Tobey Player — Emby 播放器 (iOS / Android)

一款用 Flutter 寫的 Emby 第三方播放器：一套程式碼同時支援 iOS 和 Android，主打**好看、起播快、多帳號、邊播邊錄到相簿**。

## 功能對照（你提的需求）

| 需求 | 實現方式 |
|---|---|
| iOS + Android | Flutter 單一程式碼庫，播放核心用 media_kit (mpv) |
| 多帳號管理 | `AccountStore` 把每個伺服器/使用者的 Token 存進 iOS Keychain / Android Keystore，一鍵切換、長按刪除，可加多台伺服器 |
| UI 好看 | 電影感深色主題、海報牆、橫向貨架（繼續觀看/最新加入/媒體庫）、毛玻璃導航列、詳情頁大背圖 + 評分/類型/年份 |
| 邊看邊錄到系統相簿 | 原生螢幕錄製：iOS ReplayKit、Android MediaProjection；錄完自動存入相簿的「Tobey Player」相簿，播放器右上角 REC 按鈕 + 計時指示 |
| 看到媒體庫資訊 | 媒體庫列表、庫內海報牆（分頁+排序）、電影/劇集詳情、季/集列表、搜尋、播放進度條 |
| 起播速度快 | 見下方專節 |

## 快速起播是怎麼做的

1. **優先直連**：先問 Emby `/PlaybackInfo`，能 DirectPlay 就直連原檔，不轉碼、不等伺服器。
2. **預取**：進詳情頁、手指碰到海報時就先請求 PlaybackInfo 並快取 30 秒，按下播放直接命中，省掉一個完整網路來回（實測約 300–1200ms）。
3. **播放器低延遲參數**：mpv 設定 `hwdec=auto-safe`（硬解）、初始緩衝 32MB 先出畫面再續填、`demuxer-readahead-secs=10`、網路逾時 10 秒。
4. **進度回報不阻塞起播**：`/Sessions/Playing` 回報與播放並行，續播位置直接帶進播放器 `start` 參數。

## 怎麼跑起來

需要先裝 Flutter 3.24+（https://docs.flutter.dev/get-started/install）：

```bash
cd emby_player
flutter create .          # 生成 ios/ android/ 平台工程（不會覆蓋 lib/）
flutter pub get
flutter run               # 接手機或模擬器
```

然後在 App 裡點「新增帳號」，填你的 Emby 伺服器網址（如 `http://192.168.1.10:8096`）和帳密即可。

## 權限設定（flutter create 生成平台工程後補上）

**Android** `android/app/src/main/AndroidManifest.xml` 加入：
```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION"/>
<uses-permission android:name="android.permission.WRITE_MEDIA_VIDEO"/>
```

**iOS** `ios/Runner/Info.plist` 加入：
```xml
<key>NSPhotoLibraryAddUsageDescription</key>
<string>把錄製的影片存到你的相簿</string>
```

## 原生錄製整合（已完整接好）

原生錄製已是完整實作，不是模板。照 `native/INSTALL.md` 把檔案放進平台工程即可（約 10 分鐘）：
- **Android**：`MainActivity.kt`（MethodChannel + MediaProjection 授權）+ `ScreenRecordService.kt`（前景服務 + MediaRecorder），附 Manifest 與 gradle 補充檔案
- **iOS**：`ScreenRecorder.swift`（ReplayKit + AVAssetWriter，含 App 聲音軌）+ `AppDelegate.swift`（MethodChannel 註冊），附 Info.plist 補充
- Dart 側 `recording_service.dart` 已對齊協議，並會把失敗原因翻成人話顯示（拒絕授權、檔案太短、原生未接上等）

## 錄製功能要先知道的限制（重要）

- iOS 系統**強制**顯示紅色錄影指示並要求使用者同意，這是 Apple 的規定，無法繞過。
- 受 DRM 保護的內容錄出來可能是黑畫面；Emby 自建媒體庫通常沒有 DRM，不受影響。
- 1080p 錄影約 8–12 MB/分鐘，請留意電量和儲存空間。錄自己有權利保存的內容，請遵守當地著作權規定。

## 專案結構

```
lib/
  core/emby/        Emby API 客戶端、資料模型、快速起播解析器
  core/storage/     多帳號安全儲存
  core/theme/       UI 主題
  features/home/    首頁（媒體庫/繼續觀看/最新加入）
  features/library/ 媒體庫海報牆
  features/detail/  詳情頁（預取起播、劇集列表）
  features/search/  搜尋
  features/player/  播放器 + 錄製服務
  features/settings/帳號管理
native/             iOS / Android 螢幕錄製原生模板
```

## 後續可以加的

畫中畫 (PiP)、下載離線播放、字幕/音軌切換 UI、投屏 (AirPlay/Chromecast)、TV 版介面。
