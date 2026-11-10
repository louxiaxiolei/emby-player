import 'dart:async';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';

/// 邊播邊錄 — 原生螢幕錄製橋接 (原生實作已完整接好, 見 native/ 資料夾)
/// iOS: ReplayKit (RPScreenRecorder) + AVAssetWriter 寫成 mp4, 接法見 native/ios/
/// Android: MediaProjection + MediaRecorder + 前景服務, 接法見 native/android/
/// 錄完 Dart 側用 Gal 存入系統相簿 (iOS Photos / Android MediaStore Movies)
///
/// 原生協議 (MethodChannel 'tobey/recorder'):
///   startRecording -> null / PlatformException(PERMISSION_DENIED | RECORDING_FAILED | ALREADY_PENDING)
///   stopRecording  -> mp4 絕對路徑 String
///   isRecording    -> bool
///
/// 誠實的限制:
/// - iOS 系統會顯示錄影指示, 這是 Apple 強制規定; 錄的是整個螢幕, 切到別的 App 也會錄進去
/// - Android 每次開始錄影都會彈系統授權框, 這是 Google 強制規定 (Android 14 起每次都要同意)
/// - 部分受 DRM 保護的內容錄出來會是黑畫面 (Emby 自建庫通常無 DRM, 不受影響)
/// - Android 版目前錄畫面為主; App 內部聲音沒有官方直錄管道 (需另做混流), iOS 版有錄 App 聲音
/// - 錄製期間建議關閉自動鎖屏, 並留意電量與儲存空間 (1080p 約 8-10 MB/分鐘)
class RecordingService {
  static const _ch = MethodChannel('tobey/recorder');
  final _state = StreamController<bool>.broadcast();
  Stream<bool> get isRecordingStream => _state.stream;
  bool isRecording = false;
  DateTime? _startedAt;
  Duration get elapsed => _startedAt == null ? Duration.zero : DateTime.now().difference(_startedAt!);

  /// 最近一次失敗的人話原因, UI 直接顯示給使用者
  String? lastError;

  String _friendly(PlatformException e) => switch (e.code) {
        'PERMISSION_DENIED' => '你取消了螢幕錄製授權',
        'ALREADY_PENDING' => '授權請求已經在進行中',
        'RECORDING_FAILED' => '錄製失敗${e.message == null ? '' : ': ${e.message}'}',
        _ => '錄製出錯: ${e.message ?? e.code}',
      };

  /// 上次錄好但因相簿權限沒存進去的檔案路徑, 開好權限後可重試儲存
  String? pendingFilePath;
  /// lastError 是相簿權限問題時為 true, UI 會顯示「去設定」按鈕
  bool lastErrorNeedsSettings = false;

  Future<bool> start() async {
    lastError = null;
    lastErrorNeedsSettings = false;
    // 先向系統要「只加照片」權限 (我們只存不讀, 用 Gal 的 add-only 請求最不打擾)。
    // 重點: 就算使用者這次拒絕, 也不要擋住錄製 — 先錄, 存的時候再處理權限,
    // 檔案會留在 pendingFilePath, 開好權限可重試儲存, 不會整段白錄。
    try { await Gal.requestAccess(toAlbum: true); } catch (_) {}
    try {
      await _ch.invokeMethod('startRecording');
      isRecording = true;
      _startedAt = DateTime.now();
      _state.add(true);
      return true;
    } on MissingPluginException {
      lastError = '原生錄製還沒接上, 請照 native/INSTALL.md 把原生檔案放進平台工程';
      return false;
    } on PlatformException catch (e) {
      lastError = _friendly(e);
      return false;
    }
  }

  /// 停止錄製並存入系統相簿, 回傳是否成功 (失敗原因看 lastError)
  Future<bool> stopAndSaveToGallery() async {
    lastError = null;
    lastErrorNeedsSettings = false;
    try {
      final path = await _ch.invokeMethod<String>('stopRecording');
      isRecording = false;
      _startedAt = null;
      _state.add(false);
      if (path == null || path.isEmpty) {
        lastError = '錄製檔案產生失敗 (可能錄得太短)';
        return false;
      }
      return await _saveToGallery(path);
    } on MissingPluginException {
      isRecording = false;
      _state.add(false);
      lastError = '原生錄製還沒接上, 請照 native/INSTALL.md 操作';
      return false;
    } on PlatformException catch (e) {
      isRecording = false;
      _startedAt = null;
      _state.add(false);
      lastError = _friendly(e);
      return false;
    } on GalException catch (e) {
      lastError = '存入相簿失敗: $e';
      return false;
    }
  }

  Future<bool> _saveToGallery(String path) async {
    try {
      var has = await Gal.hasAccess(toAlbum: true);
      if (!has) has = await Gal.requestAccess(toAlbum: true);
      if (!has) {
        pendingFilePath = path;
        lastErrorNeedsSettings = true;
        lastError = '相簿權限還沒開, 影片先留在暫存。去設定開啟後點「重試儲存」';
        return false;
      }
      await Gal.putVideo(path, album: 'Tobey Player');
      pendingFilePath = null;
      return true;
    } on GalException catch (e) {
      pendingFilePath = path;
      lastError = '存入相簿失敗: $e';
      return false;
    }
  }

  /// 權限開好後, 把上次沒存進去的影片補存
  Future<bool> retrySavePending() async {
    final path = pendingFilePath;
    if (path == null) return false;
    lastError = null;
    lastErrorNeedsSettings = false;
    return _saveToGallery(path);
  }

  /// 和原生側同步狀態 (例如使用者從系統介面停掉錄影時)
  Future<bool> syncNativeState() async {
    try {
      final native = await _ch.invokeMethod<bool>('isRecording') ?? false;
      if (native != isRecording) {
        isRecording = native;
        if (!native) _startedAt = null;
        _state.add(native);
      }
      return native;
    } catch (_) {
      return isRecording;
    }
  }

  void dispose() => _state.close();
}
