# 原生錄製安裝步驟（完整版）

原生錄製已經全部寫好，你只需要把檔案放到 `flutter create .` 生成的平台工程對應位置，再合併權限設定。約 10 分鐘。

> 套件名稱提醒：下面路徑用 Flutter 預設的 `com.example.emby_player`。如果你建立專案時用了別的 applicationId / bundle id，把資料夾路徑和每個 Kotlin 檔案第一行 `package`、Swift 不用改，一起換成你的即可。

## Android（約 5 分鐘）

1. 複製檔案（覆蓋同名檔）：
   - `native/android/MainActivity.kt` → `android/app/src/main/kotlin/com/example/emby_player/MainActivity.kt`
   - `native/android/ScreenRecordService.kt` → 同一個資料夾
2. 打開 `android/app/src/main/AndroidManifest.xml`，把 `native/android/AndroidManifest.additions.xml` 裡的內容合併進去（權限放 `<manifest>` 下、`<service>` 放 `<application>` 裡）。
3. 打開 `android/app/build.gradle`，確認 `minSdk >= 24`；若編譯時說找不到 `NotificationCompat` / `ServiceCompat`，照 `native/android/build.gradle.addition.txt` 加一行 androidx.core 依賴。
4. 驗證：`flutter run` 後進播放頁點右上角 REC → 應該彈出系統「開始錄製或投放？」授權框 → 同意後狀態列出現錄影圖示與常駐通知 → 再點一次停止 → 相簿裡多出「Tobey Player」相簿和剛錄的 mp4。

運作原理：MainActivity 拿授權 → 啟動前景服務 → 服務先以前景服務類型 `mediaProjection` 啟動（Android 14 強制順序）→ MediaProjection + MediaRecorder 錄到 App 快取 → 停止時把路徑回傳 Dart → Dart 用 Gal 寫入 MediaStore 相簿。

## iOS（約 5 分鐘）

1. 用 Xcode 打開 `ios/Runner.xcworkspace`，把 `native/ios/ScreenRecorder.swift` 拖進 Runner 專案（勾選 Runner target）。
2. 用 `native/ios/AppDelegate.swift` 覆蓋 `ios/Runner/AppDelegate.swift`（若你的版本裡 AppDelegate 有其他註冊邏輯，把 `registerRecorderChannel()` 方法和它的呼叫搬過去即可）。
3. 打開 `ios/Runner/Info.plist`，把 `native/ios/InfoPlist.additions.xml` 裡的兩個相簿說明 key 合併進去。
4. 驗證：`flutter run` 後進播放頁點 REC → 狀態列／靈動島出現紅色錄影指示 → 停止後到系統「照片」App 的「Tobey Player」相簿確認影片。

運作原理：AppDelegate 註冊同名 MethodChannel → ReplayKit 逐幀擷取整個螢幕 → AVAssetWriter 寫 H.264 + AAC mp4 到 tmp → 回傳路徑 → Dart 用 Gal 存入 Photos。

## 協議對照（Dart ↔ 原生，方便除錯）

| 方法 | Android | iOS |
|---|---|---|
| `startRecording` | 彈 MediaProjection 授權，同意且服務開始錄影才回成功；拒絕回 `PERMISSION_DENIED` | ReplayKit 開始擷取；系統不給錄（例如限制模式）回 `RECORDING_FAILED` |
| `stopRecording` | 停 recorder，回 mp4 絕對路徑；太短或失敗回 `RECORDING_FAILED` | 停擷取並完成寫檔，回 mp4 路徑 |
| `isRecording` | 服務靜態狀態 | ScreenRecorder 狀態 |

## 已知限制

- Android 14 起，每次開始錄影系統都會重新彈授權框，無法記住同意，這是 Google 的規定。
- Android 版錄的是畫面；App 內部聲音沒有官方直錄管道（要用 AudioPlaybackCapture + MediaMuxer 混流，是獨立的一塊功能）。iOS 版透過 ReplayKit 的 audioApp 通道有錄 App 聲音。
- iOS 錄的是整個螢幕，錄影中切到別的 App 也會被錄進去，提醒使用者注意隱私畫面。
- DRM 內容可能錄到黑畫面；Emby 自建庫通常沒有 DRM。
