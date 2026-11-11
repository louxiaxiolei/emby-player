import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/download/download_manager.dart';

/// 下載列表: 後台下載任務的進度/取消/完成後分享存檔案都在這裡 (帳號頁進入)
class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key});
  @override Widget build(BuildContext context) {
    final dm = context.watch<DownloadManager>();
    return Scaffold(
      appBar: AppBar(title: const Text('下載')),
      body: dm.tasks.isEmpty
        ? const Center(child: Text('尚無下載\n在影片詳情頁點下載圖示即可背景下載',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.white54, height: 1.6)))
        : ListView.separated(
            itemCount: dm.tasks.length,
            separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
            itemBuilder: (_, i) {
              final t = dm.tasks[i];
              return Padding(padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 3),
                    Text(t.fileName, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: Colors.white38)),
                    const SizedBox(height: 8),
                    if (t.status == DownloadStatus.running) ...[
                      LinearProgressIndicator(value: t.progress),
                      const SizedBox(height: 6),
                      Text(t.progress != null
                          ? '${(t.progress! * 100).toStringAsFixed(1)}% · ${t.sizeText}'
                          : t.sizeText,
                        style: const TextStyle(fontSize: 12, color: Colors.white60)),
                    ] else
                      Text(t.note, style: TextStyle(fontSize: 12.5,
                        color: t.status == DownloadStatus.done ? Colors.greenAccent : Colors.white60)),
                  ])),
                  if (t.status == DownloadStatus.running)
                    IconButton(tooltip: '取消下載', icon: const Icon(Icons.close, size: 20),
                      onPressed: () => dm.cancel(t.itemId))
                  else ...[
                    if (t.status == DownloadStatus.done && !t.photoCompatible)
                      IconButton(tooltip: '分享 / 存到檔案',
                        icon: const Icon(Icons.ios_share, size: 20),
                        onPressed: () => Share.shareXFiles([XFile(t.savePath)], subject: t.fileName)),
                    IconButton(tooltip: '移除紀錄', icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: () => dm.remove(t)),
                  ],
                ]));
            }),
    );
  }
}
