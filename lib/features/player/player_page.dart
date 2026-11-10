import 'dart:async';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../settings/account_controller.dart';
import 'recording_service.dart';

class PlayerPage extends StatefulWidget {
  final EmbyItem item; const PlayerPage({super.key, required this.item});
  @override State<PlayerPage> createState() => _PlayerPageState();
}
class _PlayerPageState extends State<PlayerPage> {
  late final Player _player;
  late final VideoController _vc;
  final _recorder = RecordingService();
  Timer? _progressTimer; bool _recording = false;

  @override void initState() { super.initState();
    // 起播加速: mpv 低延遲設定 — 小初始緩衝先出畫面, 背景再續填
    _player = Player(configuration: const PlayerConfiguration(bufferSize: 32 * 1024 * 1024));
    _vc = VideoController(_player);
    _initPlayback();
    _recorder.isRecordingStream.listen((v) { if (mounted) setState(() => _recording = v); });
  }
  Future<void> _initPlayback() async {
    final ctrl = context.read<AccountController>();
    final platform = _player.platform as dynamic;
    // mpv 屬性: 硬解優先、網路快取、快速 seek
    await platform.setProperty('hwdec', 'auto-safe');
    await platform.setProperty('cache', 'yes');
    await platform.setProperty('demuxer-max-bytes', '67108864');
    await platform.setProperty('demuxer-readahead-secs', '10');
    await platform.setProperty('network-timeout', '10');
    final source = await PlaybackResolver(ctrl.active!).resolve(widget.item.id);
    await _player.open(Media(source.url,
      start: widget.item.resumePosition > Duration.zero ? widget.item.resumePosition : null));
    final client = ctrl.client!;
    // 進度回報與播放並行, 不阻塞起播
    unawaited(client.reportStart(widget.item.id, '').catchError((_) {}));
    _progressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      client.reportProgress(widget.item.id, '', _player.state.position,
        isPaused: !_player.state.playing).catchError((_) {});
    });
  }
  void _showRecordResult(bool ok, String okText) {
    if (!mounted) return;
    SnackBarAction? action;
    if (!ok && _recorder.pendingFilePath != null) {
      action = SnackBarAction(label: '重試儲存', onPressed: () async {
        final retried = await _recorder.retrySavePending();
        _showRecordResult(retried, '已存到系統相簿 (Tobey Player 相簿)');
      });
    } else if (!ok && _recorder.lastErrorNeedsSettings) {
      action = SnackBarAction(label: '去設定', onPressed: () => openAppSettings());
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 6),
      content: Text(ok ? okText : (_recorder.lastError ?? '操作失敗')),
      action: action));
  }
  Future<void> _toggleRecord() async {
    if (_recording) {
      final ok = await _recorder.stopAndSaveToGallery();
      _showRecordResult(ok, '已存到系統相簿 (Tobey Player 相簿)');
    } else {
      final ok = await _recorder.start();
      if (!ok) _showRecordResult(false, '');
    }
  }
  @override void dispose() {
    _progressTimer?.cancel();
    final ctrl = context.read<AccountController>();
    ctrl.client?.reportStopped(widget.item.id, '', _player.state.position).catchError((_) {});
    if (_recorder.isRecording) _recorder.stopAndSaveToGallery();
    _recorder.dispose(); _player.dispose(); super.dispose();
  }
  @override Widget build(BuildContext context) => Scaffold(backgroundColor: Colors.black,
    body: Stack(children: [
      Center(child: Video(controller: _vc, controls: MaterialVideoControls)),
      // 返回鍵: 左上角圓形半透明按鈕, 全螢幕外也能隨時退出播放頁
      Positioned(top: 44, left: 16, child: SafeArea(child: Material(
        color: Colors.black54, shape: const CircleBorder(),
        child: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white, size: 20),
          tooltip: '返回',
          onPressed: () => Navigator.of(context).pop())))),
      // 錄製按鈕: 紅點 + 計時, 疊在播放器右上, 不擋主要操作
      Positioned(top: 44, right: 16, child: SafeArea(child: Row(children: [
        if (_recording) Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
          child: const Row(children: [Icon(Icons.circle, color: Colors.red, size: 10),
            SizedBox(width: 6), Text('REC', style: TextStyle(color: Colors.white, fontSize: 12))])),
        const SizedBox(width: 8),
        FloatingActionButton.small(
          heroTag: 'record', backgroundColor: _recording ? Colors.red : Colors.white24,
          onPressed: _toggleRecord,
          child: Icon(_recording ? Icons.stop : Icons.fiber_manual_record, color: Colors.white)),
      ]))),
    ]));
}
void unawaited(Future<void> f) {}
