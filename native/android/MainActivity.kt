package com.example.emby_player

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Android 錄製的 MethodChannel 橋接 — 完整實作。
 *
 * 安裝方式: `flutter create .` 生成平台工程後, 把本檔複製到
 *   android/app/src/main/kotlin/com/example/emby_player/MainActivity.kt
 * 覆蓋同名檔案 (套件名稱若你有改, 第一行 package 要一起改),
 * 再把 ScreenRecordService.kt 放到同一個資料夾。
 *
 * Dart <-> 原生協議 (與 lib/features/player/recording_service.dart 對應):
 *   startRecording -> 先彈系統 MediaProjection 授權; 使用者同意且前景服務開始錄影後才回 success,
 *                     拒絕回 error code = "PERMISSION_DENIED"
 *   stopRecording  -> 停止並回傳 mp4 絕對路徑 (String), 失敗回 "RECORDING_FAILED"
 *   isRecording    -> 回傳 Boolean
 */
class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "tobey/recorder"
        private const val REQUEST_MEDIA_PROJECTION = 7001
    }

    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startRecording" -> startRecording(result)
                    "stopRecording" -> {
                        val path = ScreenRecordService.stopRecording()
                        if (path != null) result.success(path)
                        else result.error("RECORDING_FAILED", "停止錄製失敗或檔案太短", null)
                    }
                    "isRecording" -> result.success(ScreenRecordService.isRecording)
                    else -> result.notImplemented()
                }
            }
    }

    private fun startRecording(result: MethodChannel.Result) {
        if (ScreenRecordService.isRecording) {
            result.success(null)
            return
        }
        if (pendingResult != null) {
            result.error("ALREADY_PENDING", "授權請求進行中", null)
            return
        }
        pendingResult = result
        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        @Suppress("DEPRECATION")
        startActivityForResult(mpm.createScreenCaptureIntent(), REQUEST_MEDIA_PROJECTION)
    }

    @Deprecated("FlutterActivity 仍走 onActivityResult 轉發螢幕擷取結果")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_MEDIA_PROJECTION) return
        val result = pendingResult ?: return
        pendingResult = null

        if (resultCode != Activity.RESULT_OK || data == null) {
            result.error("PERMISSION_DENIED", "使用者拒絕了螢幕錄製授權", null)
            return
        }
        // Android 14: 必須用 startForegroundService, 且 Service 內要先 startForeground 才能建 projection
        val serviceIntent = Intent(this, ScreenRecordService::class.java).apply {
            action = ScreenRecordService.ACTION_START
            putExtra(ScreenRecordService.EXTRA_RESULT_CODE, resultCode)
            putExtra(ScreenRecordService.EXTRA_DATA, data)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(serviceIntent)
        } else {
            startService(serviceIntent)
        }
        // Service 是同步啟動 recorder 的; 這裡短暫確認狀態後回覆 Dart
        window.decorView.postDelayed({
            if (ScreenRecordService.isRecording) result.success(null)
            else result.error("RECORDING_FAILED", "錄製服務啟動失敗", null)
        }, 300)
    }
}
