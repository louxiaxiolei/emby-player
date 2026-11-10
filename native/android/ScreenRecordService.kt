package com.example.emby_player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import java.io.File

/**
 * Android 邊播邊錄 — 完整實作。
 *
 * 流程 (Android 14 的規定順序, 順序錯了會直接丟 SecurityException):
 * 1. MainActivity 先呼叫 MediaProjectionManager.createScreenCaptureIntent() 拿使用者同意
 * 2. 同意後把 resultCode + data 用 Intent 傳進本 Service, 並 startForegroundService()
 * 3. Service 先 startForeground(..., FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
 * 4. 之後才能 getMediaProjection() -> 建立 MediaRecorder -> 建立 VirtualDisplay -> start()
 *
 * 停止: MainActivity 呼叫 stopRecording() (companion 轉到目前 instance),
 * 依序 stop/reset/release recorder -> release VirtualDisplay -> stop projection -> 回傳 mp4 路徑。
 *
 * 注意: 這裡錄的是「畫面」。App 內部聲音用 MediaRecorder 沒有官方直錄管道,
 * 需要 AudioPlaybackCapture + MediaMuxer 另行混流, 不在本檔範圍;
 * 若把 ENABLE_MIC 改成 true 可同時錄麥克風 (旁白場景), 預設關閉。
 */
class ScreenRecordService : Service() {

    companion object {
        const val ACTION_START = "com.example.emby_player.recorder.START"
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_DATA = "data_intent"
        private const val NOTIFICATION_ID = 1001
        private const val CHANNEL_ID = "tobey_recording"
        private const val ENABLE_MIC = false
        // FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION = 32 (1 shl 5), 用字面值避免版本編譯問題
        private const val FGS_TYPE_MEDIA_PROJECTION = 32

        @Volatile private var instance: ScreenRecordService? = null
        @Volatile var isRecording: Boolean = false
            private set

        /** 給 MainActivity 的停止入口: 回傳錄好的 mp4 絕對路徑, 沒在錄時回 null */
        fun stopRecording(): String? = instance?.stopInternal()
    }

    private var projection: MediaProjection? = null
    private var recorder: MediaRecorder? = null
    private var virtualDisplay: android.hardware.display.VirtualDisplay? = null
    private var outputFile: File? = null

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            if (isRecording) stopInternal()
        }
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
        createNotificationChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_START) {
            val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
            @Suppress("DEPRECATION")
            val data: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(EXTRA_DATA, Intent::class.java)
            } else {
                intent.getParcelableExtra(EXTRA_DATA)
            }
            if (data == null || resultCode == 0) {
                stopSelf()
                return START_NOT_STICKY
            }
            startForegroundWithType()
            try {
                startInternal(resultCode, data)
            } catch (e: Exception) {
                stopInternal()
                stopSelf()
            }
        }
        return START_STICKY
    }

    private fun startForegroundWithType() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, FGS_TYPE_MEDIA_PROJECTION)
        } else {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, 0)
        }
    }

    private fun startInternal(resultCode: Int, data: Intent) {
        if (isRecording) return
        val metrics = currentDisplayMetrics()
        // 寬高必須是偶數, 否則部分裝置的 H.264 編碼器會 prepare 失敗
        val width = metrics.widthPixels - metrics.widthPixels % 2
        val height = metrics.heightPixels - metrics.heightPixels % 2
        val density = metrics.densityDpi

        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        projection = mpm.getMediaProjection(resultCode, data)
        projection?.registerCallback(projectionCallback, Handler(Looper.getMainLooper()))

        outputFile = File(cacheDir, "tobey-${System.currentTimeMillis()}.mp4")

        // 畫質拉滿: 優先 HEVC 30 Mbps, 編碼器不支援時退回 H.264 30 Mbps
        try {
            prepareRecorder(MediaRecorder.VideoEncoder.HEVC, width, height)
        } catch (e: Exception) {
            try { recorder?.release() } catch (_: Exception) {}
            recorder = null
            prepareRecorder(MediaRecorder.VideoEncoder.H264, width, height)
        }

        virtualDisplay = projection?.createVirtualDisplay(
            "TobeyRecorder",
            width, height, density,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            recorder!!.surface, null, null
        )
        recorder?.start()
        isRecording = true
    }

    private fun prepareRecorder(encoder: Int, width: Int, height: Int) {
        @Suppress("DEPRECATION")
        val rec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) MediaRecorder(this) else MediaRecorder()
        rec.apply {
            if (ENABLE_MIC) setAudioSource(MediaRecorder.AudioSource.MIC)
            setVideoSource(MediaRecorder.VideoSource.SURFACE)
            setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            setVideoEncoder(encoder)
            if (ENABLE_MIC) setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            setVideoEncodingBitRate(30_000_000)
            setVideoFrameRate(30)
            setVideoSize(width, height)
            setOutputFile(outputFile!!.absolutePath)
            prepare()
        }
        recorder = rec
    }

    /** 停止並清理。錄不到約 1 秒時 stop() 會丟例外, 此時刪檔回 null */
    fun stopInternal(): String? {
        if (!isRecording) return null
        isRecording = false
        var path: String? = null
        try {
            recorder?.stop()
            path = outputFile?.absolutePath
        } catch (e: RuntimeException) {
            outputFile?.delete()
            path = null
        } finally {
            try { recorder?.reset() } catch (_: Exception) {}
            try { recorder?.release() } catch (_: Exception) {}
            recorder = null
            try { virtualDisplay?.release() } catch (_: Exception) {}
            virtualDisplay = null
            try {
                projection?.unregisterCallback(projectionCallback)
                projection?.stop()
            } catch (_: Exception) {}
            projection = null
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        return path
    }

    override fun onDestroy() {
        if (isRecording) stopInternal()
        instance = null
        super.onDestroy()
    }

    private fun currentDisplayMetrics(): DisplayMetrics {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            DisplayMetrics().also {
                it.widthPixels = bounds.width()
                it.heightPixels = bounds.height()
                it.densityDpi = resources.configuration.densityDpi
            }
        } else {
            @Suppress("DEPRECATION")
            DisplayMetrics().also { wm.defaultDisplay.getRealMetrics(it) }
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "錄影中", NotificationManager.IMPORTANCE_LOW)
            (getSystemService(NotificationManager::class.java)).createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Tobey Player 錄製中")
            .setContentText("正在錄製螢幕, 回到 App 點 REC 按鈕停止")
            .setSmallIcon(android.R.drawable.presence_video_online)
            .setOngoing(true)
            .build()
}
