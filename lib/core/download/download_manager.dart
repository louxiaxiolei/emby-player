import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import '../emby/emby_client.dart';

enum DownloadStatus { running, done, error, cancelled }

/// 一個原片下載任務 (由 DownloadManager 持有, 不綁任何頁面 — 使用者切頁/切分頁都不中斷)
class DownloadTask {
  final String itemId;
  final String title;
  final String fileName;
  final bool photoCompatible;
  String savePath = '';
  int received = 0;
  int total;
  DownloadStatus status = DownloadStatus.running;
  String note = '';
  CancelToken? token;
  DownloadTask({required this.itemId, required this.title, required this.fileName,
    required this.total, required this.photoCompatible});
  double? get progress => total > 0 ? (received / total).clamp(0, 1) : null;
  String get sizeText => total > 0
    ? '${(received / 1000000000).toStringAsFixed(2)} / ${(total / 1000000000).toStringAsFixed(2)} GB'
    : '已下載 ${(received / 1000000).toStringAsFixed(0)} MB';
}

/// 後台下載管理器: App 級單例 (Provider), 任務在這裡跑, 詳情頁只是發起與顯示狀態。
/// 完成後: 可入相簿的格式自動存相簿; 其他格式留在 App 下載區, 到下載列表分享存檔案。
class DownloadManager extends ChangeNotifier {
  final List<DownloadTask> tasks = [];
  DownloadTask? taskFor(String itemId) {
    for (final t in tasks) { if (t.itemId == itemId) return t; }
    return null;
  }
  int get activeCount => tasks.where((t) => t.status == DownloadStatus.running).length;

  Future<void> start({required EmbyClient client, required String itemId,
      required String title, required String fileName, required int totalBytes,
      required bool photoCompatible}) async {
    final existing = taskFor(itemId);
    if (existing != null && existing.status == DownloadStatus.running) return;
    if (existing != null) tasks.remove(existing);
    final task = DownloadTask(itemId: itemId, title: title, fileName: fileName,
      total: totalBytes, photoCompatible: photoCompatible);
    tasks.insert(0, task);
    notifyListeners();
    try {
      final dir = await getApplicationDocumentsDirectory();
      final dlDir = Directory('${dir.path}/downloads');
      if (!await dlDir.exists()) await dlDir.create(recursive: true);
      task.savePath = '${dlDir.path}/$fileName';
      final token = CancelToken();
      task.token = token;
      var lastNotify = 0;
      await client.downloadOriginal(itemId, task.savePath, cancelToken: token,
        onProgress: (r, t) {
          task.received = r;
          if (t > 0) task.total = t;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastNotify > 400) { lastNotify = now; notifyListeners(); }
        });
      if (photoCompatible) {
        try { await Gal.requestAccess(toAlbum: true); } catch (_) {}
        await Gal.putVideo(task.savePath, album: 'Tobey Player');
        try { await File(task.savePath).delete(); } catch (_) {}
        task.note = '已存入相簿 (Tobey Player 相簿)';
      } else {
        task.note = '已下載完成, 在「帳號 → 下載」裡可分享存到檔案';
      }
      task.status = DownloadStatus.done;
    } on DioException catch (e) {
      final cancelled = e.type == DioExceptionType.cancel;
      task.status = cancelled ? DownloadStatus.cancelled : DownloadStatus.error;
      task.note = cancelled ? '已取消' : '下載失敗: ${e.message ?? e.type}';
      try { if (task.savePath.isNotEmpty) await File(task.savePath).delete(); } catch (_) {}
    } catch (e) {
      task.status = DownloadStatus.error;
      task.note = '處理失敗: $e';
    }
    notifyListeners();
  }

  void cancel(String itemId) => taskFor(itemId)?.token?.cancel();
  void remove(DownloadTask t) { tasks.remove(t); notifyListeners(); }
}
