import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/emby/emby_client.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../../core/theme/app_theme.dart';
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
  EmbyClient? _client; // initState 就先存好 — dispose 裡不能再碰 context
  // 音軌 / 字幕 / 即時速率
  List<AudioTrack> _audioTracks = [];
  List<SubtitleTrack> _subTracks = [];
  Track? _currentTrack;
  List<ExternalSubtitle> _extSubs = [];
  ExternalSubtitle? _activeExtSub;
  String _rate = '';
  Timer? _rateTimer;

  @override void initState() { super.initState();
    _client = context.read<AccountController>().client;
    // 播放頁強制橫屏 + 沉浸式全螢幕, 離開時在 dispose 還原
    SystemChrome.setPreferredOrientations(
      [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 起播加速: mpv 低延遲設定 — 小初始緩衝先出畫面, 背景再續填
    _player = Player(configuration: const PlayerConfiguration(bufferSize: 32 * 1024 * 1024));
    _vc = VideoController(_player);
    _player.stream.tracks.listen((t) { if (mounted) setState(() {
      _audioTracks = t.audio; _subTracks = t.subtitle; }); });
    _player.stream.track.listen((t) { if (mounted) setState(() => _currentTrack = t); });
    _rateTimer = Timer.periodic(const Duration(seconds: 1), (_) => _pollRate());
    _initPlayback();
    _recorder.isRecordingStream.listen((v) { if (mounted) setState(() => _recording = v); });
  }
  /// 即時速率: 優先 mpv 的 cache-speed (實際下載速度), 沒有就用串流碼率
  Future<void> _pollRate() async {
    try {
      final platform = _player.platform as dynamic;
      var bytes = int.tryParse('${await platform.getProperty('cache-speed')}') ?? 0;
      if (bytes <= 0) {
        final vb = int.tryParse('${await platform.getProperty('video-bitrate')}') ?? 0;
        final ab = int.tryParse('${await platform.getProperty('audio-bitrate')}') ?? 0;
        bytes = (vb + ab) ~/ 8;
      }
      final text = bytes <= 0 ? '' : (bytes >= 1000000
        ? '${(bytes / 1000000).toStringAsFixed(2)} MB/s'
        : '${(bytes / 1000).toStringAsFixed(0)} KB/s');
      if (mounted && text != _rate) setState(() => _rate = text);
    } catch (_) {}
  }
  void _showAudioSheet() {
    showModalBottomSheet(context: context, backgroundColor: AppTheme.surface,
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(16), child: Text('音軌',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
        if (_audioTracks.isEmpty) const ListTile(title: Text('此檔案沒有可切換的音軌',
          style: TextStyle(color: Colors.white54))),
        ..._audioTracks.map((t) => ListTile(
          leading: Icon(_currentTrack?.audio == t ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            color: _currentTrack?.audio == t ? AppTheme.accent2 : Colors.white38),
          title: Text(t.title ?? t.language ?? '音軌 ${t.id}'),
          subtitle: Text([t.language, t.codec].where((e) => e != null && e.isNotEmpty).join(' · '),
            style: const TextStyle(color: Colors.white38, fontSize: 12)),
          onTap: () { _player.setAudioTrack(t); Navigator.pop(ctx); })),
        const SizedBox(height: 8),
      ])));
  }
  void _showSubtitleSheet() {
    showModalBottomSheet(context: context, backgroundColor: AppTheme.surface,
      builder: (ctx) => SafeArea(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(16), child: Text('字幕',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
        ListTile(
          leading: Icon(_activeExtSub == null && _currentTrack?.subtitle == SubtitleTrack.no()
            ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            color: _activeExtSub == null && _currentTrack?.subtitle == SubtitleTrack.no()
              ? AppTheme.accent2 : Colors.white38),
          title: const Text('關閉字幕'),
          onTap: () { setState(() => _activeExtSub = null);
            _player.setSubtitleTrack(SubtitleTrack.no()); Navigator.pop(ctx); }),
        ..._subTracks.where((t) => t.id != 'no' && t.id != 'auto').map((t) => ListTile(
          leading: Icon(_activeExtSub == null && _currentTrack?.subtitle == t
            ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            color: _activeExtSub == null && _currentTrack?.subtitle == t ? AppTheme.accent2 : Colors.white38),
          title: Text(t.title ?? t.language ?? '字幕 ${t.id}'),
          subtitle: Text(t.language ?? '', style: const TextStyle(color: Colors.white38, fontSize: 12)),
          onTap: () { setState(() => _activeExtSub = null);
            _player.setSubtitleTrack(t); Navigator.pop(ctx); })),
        if (_extSubs.isNotEmpty) ...[
          const Divider(color: Colors.white12),
          const ListTile(title: Text('Emby 外掛字幕', style: TextStyle(color: Colors.white54, fontSize: 13))),
          ..._extSubs.map((s) => ListTile(
            leading: Icon(_activeExtSub == s ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: _activeExtSub == s ? AppTheme.accent2 : Colors.white38),
            title: Text(s.title),
            subtitle: Text(s.language ?? '', style: const TextStyle(color: Colors.white38, fontSize: 12)),
            onTap: () { setState(() => _activeExtSub = s);
              _player.setSubtitleTrack(SubtitleTrack.uri(s.url, title: s.title, language: s.language));
              Navigator.pop(ctx); })),
        ],
        const SizedBox(height: 8),
      ]))));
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
    if (mounted) setState(() => _extSubs = source.externalSubtitles);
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
    if (_recording) { await _stopRecording(); return; }
    // 第一次錄影先講清楚: 開始後畫面按鈕會全隱藏 (才不會被錄進去), 點兩下畫面停止
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('tobey_record_hint_v1') != true) {
      if (!mounted) return;
      final go = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('錄影小提示'),
        content: const Text('開始錄影後, 畫面上所有按鈕和控制列會自動隱藏, 不會被錄進去。\n\n錄影中想停止: 點兩下畫面即可。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('知道了, 開始錄影')),
        ])) ?? false;
      await prefs.setBool('tobey_record_hint_v1', true);
      if (!go) return;
    }
    final ok = await _recorder.start();
    if (!ok) _showRecordResult(false, '');
  }
  Future<void> _stopRecording() async {
    final ok = await _recorder.stopAndSaveToGallery();
    _showRecordResult(ok, '已存到系統相簿 (Tobey Player 相簿)');
  }
  @override void dispose() {
    // 關鍵: dispose 裡絕對不要用 context (widget 已 deactivated, context.read 會拋例外,
    // 例外會讓後面的 _player.dispose() 沒執行到 → 返回後還在背景播放, 只能殺 App)。
    // 所有清理都只用 initState 存好的欄位, 並且先停播放器再做其他事。
    _progressTimer?.cancel();
    _rateTimer?.cancel();
    Duration pos = Duration.zero;
    try { pos = _player.state.position; } catch (_) {}
    try { _player.stop(); } catch (_) {}
    try { _player.dispose(); } catch (_) {}
    _client?.reportStopped(widget.item.id, '', pos).catchError((_) {});
    if (_recorder.isRecording) _recorder.stopAndSaveToGallery();
    _recorder.dispose();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }
  @override Widget build(BuildContext context) => Scaffold(backgroundColor: Colors.black,
    body: Stack(children: [
      Center(child: Video(controller: _vc,
        // 錄影中關掉控制列 — 畫面上任何 UI 都會被 ReplayKit 錄進去
        controls: _recording ? NoVideoControls : MaterialVideoControls)),
      // 錄影中的透明手勢層: 點兩下畫面停止錄影 (不顯示任何 UI)
      if (_recording) Positioned.fill(child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: _stopRecording,
        child: Container(color: Colors.transparent))),
      // 返回鍵: 左上角圓形半透明按鈕 + 片名, 隨時可退出播放頁 (退出即停播, 見 dispose)
      if (!_recording) Positioned(top: 12, left: 12, child: SafeArea(child: Row(children: [
        Material(color: Colors.black54, shape: const CircleBorder(),
          child: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white, size: 20),
            tooltip: '返回',
            onPressed: () => Navigator.of(context).pop())),
        const SizedBox(width: 10),
        ConstrainedBox(constraints: const BoxConstraints(maxWidth: 320),
          child: Text(widget.item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600,
              shadows: [Shadow(color: Colors.black87, blurRadius: 6)]))),
      ]))),
      // 右上工具列: 即時速率 + 音軌 + 字幕 + 錄製 (錄影中整列隱藏, 不入鏡)
      if (!_recording) Positioned(top: 12, right: 12, child: SafeArea(child: Row(children: [
        if (_rate.isNotEmpty) Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
          child: Row(children: [const Icon(Icons.arrow_downward, color: Colors.lightGreenAccent, size: 11),
            const SizedBox(width: 3),
            Text(_rate, style: const TextStyle(color: Colors.white, fontSize: 11.5))])),
        const SizedBox(width: 8),
        Material(color: Colors.black54, shape: const CircleBorder(),
          child: IconButton(icon: const Icon(Icons.audiotrack, color: Colors.white, size: 19),
            tooltip: '音軌', onPressed: _showAudioSheet)),
        const SizedBox(width: 8),
        Material(color: Colors.black54, shape: const CircleBorder(),
          child: IconButton(icon: const Icon(Icons.subtitles, color: Colors.white, size: 19),
            tooltip: '字幕', onPressed: _showSubtitleSheet)),
        const SizedBox(width: 8),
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
