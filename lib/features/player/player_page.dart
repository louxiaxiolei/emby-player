import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/app_info.dart';
import '../../core/emby/emby_client.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../../core/theme/app_theme.dart';
import '../settings/account_controller.dart';
import 'recording_service.dart';
import 'subtitle_engine.dart';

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
  List<EmbySubtitleStream> _embySubs = [];
  EmbySubtitleStream? _activeEmbySub;
  EmbySubtitleStream? _pendingMpvSub; // 已選但等 mpv 軌道清單就緒才對軌的內嵌字幕
  // mpv 選軌驗證 / 重試狀態: 只有讀回 sid 才算生效, 失敗重試用
  int _mpvRetryCount = 0;
  EmbySubtitleStream? _lastMpvSub;
  SubtitleTrack? _lastMpvTrack;
  String? _mediaSourceId;
  // 字幕自渲染 (不走 mpv 字幕渲染): 解析後的時間軸 + 當前應顯示的文字
  List<SubCue> _cues = const [];
  String _subText = '';
  String _subDiag = '字幕尚未載入'; // 診斷訊息: 顯示在字幕選單頂部, 失敗不再靜默
  String _embyInv = ''; // Emby 字幕流清單 (診斷用)
  String _mpvInv = '';  // mpv 實際軌道清單 (診斷用)
  String _actualState = ''; // 播放器核心讀回的實際狀態 (診斷用, 與「意圖」分開顯示)
  String? _subBanner;   // 起播後短暫顯示的字幕狀態橫幅 (不用開選單也看得到結果)
  Timer? _bannerTimer;
  void _showSubBanner(String text) {
    if (!mounted) return;
    setState(() => _subBanner = text);
    _bannerTimer?.cancel();
    _bannerTimer = Timer(const Duration(seconds: 7), () {
      if (mounted) setState(() => _subBanner = null);
    });
  }
  // 自訂控制層狀態
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;
  bool _playing = false;
  bool _buffering = true;
  bool _controlsVisible = true;
  Timer? _hideTimer;
  int _lastPosBucket = -1;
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
    _player.stream.tracks.listen((t) {
      if (!mounted) return;
      setState(() { _audioTracks = t.audio; _subTracks = t.subtitle; });
      if (t.subtitle.isNotEmpty) {
        final inv = t.subtitle.where((x) => x.id != 'no' && x.id != 'auto')
          .map((x) => '${x.id}:${x.language ?? '?'}:${x.title ?? ''}').join(' | ');
        if (inv != _mpvInv && mounted) setState(() => _mpvInv = inv);
      }
      // 軌道清單剛到齊: 補套用先前選好的內嵌字幕 (起播當下軌道還沒載入, 直接對軌會失敗)
      // 只有驗證通過才清 pending、才顯示「已開啟」; 失敗則保留 pending, 等重試
      final pending = _pendingMpvSub;
      if (pending != null && t.subtitle.isNotEmpty) {
        unawaited(_applyPendingMpvSub(pending));
      }
    });
    _player.stream.track.listen((t) { if (mounted) setState(() => _currentTrack = t); });
    _player.stream.position.listen((p) {
      if (!mounted) return;
      final bucket = p.inMilliseconds ~/ 250;
      final t = cueTextAt(_cues, p);
      if (bucket != _lastPosBucket || t != _subText) {
        _lastPosBucket = bucket;
        setState(() { _pos = p; _subText = t; });
      } else { _pos = p; }
    });
    _player.stream.duration.listen((d) { if (mounted && d != _dur) setState(() => _dur = d); });
    _player.stream.playing.listen((v) {
      if (!mounted) return;
      setState(() => _playing = v);
      if (v) { _pokeControls(); } else { _hideTimer?.cancel(); if (!_controlsVisible) setState(() => _controlsVisible = true); }
    });
    _player.stream.buffering.listen((v) { if (mounted && v != _buffering) setState(() => _buffering = v); });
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
  /// 控制層: 有互動就顯示並重計時, 播放中 3.5 秒無操作自動隱藏 (暫停時常駐)
  void _pokeControls() {
    if (!_controlsVisible && mounted) setState(() => _controlsVisible = true);
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted && _playing && !_recording) setState(() => _controlsVisible = false);
    });
  }
  void _toggleControls() {
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else { _pokeControls(); }
  }
  String _fmt(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
    return '${h > 0 ? '$h:' : ''}$mm:${s.toString().padLeft(2, '0')}';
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
  /// 選一條 Emby 字幕流 (v1.0.8 改自渲染): 文字型字幕由 App 下載原文 (Emby 端轉 UTF-8 SRT),
  /// 在 Dart 解析成時間軸, 播放時按位置自己上屏 — 完全繞開 mpv/libass 的字幕渲染
  /// (v1.0.6 網址直載、v1.0.7 SubtitleTrack.data 兩條 mpv 路徑真機都選了不顯示)。
  /// 圖形字幕 (PGS 等) 沒法文字化, 仍交回 mpv 內嵌軌; 內嵌文字軌下載失敗時也退回 mpv 軌。
  Future<void> _selectEmbySubtitle(EmbySubtitleStream s, {bool silent = false}) async {
    // _activeEmbySub 只在驗證通過後才賦值: 選中意圖不等於實際生效,
    // 避免單選框 / 橫幅先顯示已開啟、實際 sid 卻是 no
    setState(() { _subDiag = '下載中: ${s.title}…'; });
    if (s.isTextBased && _client != null && _mediaSourceId != null) {
      try {
        final cands = await _client!.fetchSubtitleCandidates(
          itemId: widget.item.id, mediaSourceId: _mediaSourceId!, stream: s);
        for (final c in cands) {
          final cues = parseSubtitles(c.text);
          if (cues.isNotEmpty) {
            _pendingMpvSub = null;
            _lastMpvSub = null; _lastMpvTrack = null; _mpvRetryCount = 0;
            await _player.setSubtitleTrack(SubtitleTrack.no()); // 關掉 mpv 字幕防雙重顯示
            if (mounted) setState(() { _activeEmbySub = s; _cues = cues; _subText = cueTextAt(cues, _pos);
              _subDiag = '已載入 (${c.label}): 共 ${cues.length} 條'; });
            return;
          }
        }
        if (mounted) setState(() =>
          _subDiag = '下載到內容但解析不出字幕 (${cands.map((c) => c.label).join(', ')})');
      } catch (e) {
        if (mounted) setState(() => _subDiag = '下載失敗: $e');
      }
    } else if (mounted) {
      setState(() => _subDiag = '圖形字幕或缺少來源資訊, 改走播放器內嵌軌');
    }
    var ok = false;
    if (!s.isExternal || !s.isTextBased) {
      if (_subTracks.where((t) => t.id != 'no' && t.id != 'auto').isEmpty) {
        // mpv 軌道清單還沒到 (起播瞬間): 先記下, 軌道一到由 tracks 監聽補套用;
        // 另外 2.5 秒後再補試一次 (避免監聽沒觸發)
        _pendingMpvSub = s;
        if (mounted) setState(() =>
          _subDiag = '已選「${s.title}」, 等播放器軌道就緒後自動套用…');
        Future.delayed(const Duration(milliseconds: 2500), () async {
          if (mounted && _pendingMpvSub == s &&
              await _selectMatchingMpvSubtitle(s)) {
            if (!mounted || _pendingMpvSub != s) return;
            _pendingMpvSub = null;
            setState(() { _activeEmbySub = s; _cues = const []; _subText = '';
              _subDiag = '已套用內嵌字幕: ${s.title}'; });
            _showSubBanner('字幕已開啟: ${s.title}');
          }
          // 失敗則保留 pending, 由 _verifyMpvSub 重試或下一次 tracks 更新再試
        });
        return;
      }
      ok = await _selectMatchingMpvSubtitle(s);
    }
    if (ok) {
      if (mounted) setState(() { _activeEmbySub = s; _cues = const []; _subText = '';
        _subDiag = '改用播放器內嵌字幕軌顯示'; });
      _showSubBanner('字幕已開啟: ${s.title}');
    }
    if (!ok && !silent && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_subDiag)));
    }
  }
  void _clearSubtitles() {
    _pendingMpvSub = null;
    _lastMpvSub = null; _lastMpvTrack = null; _mpvRetryCount = 0;
    setState(() { _activeEmbySub = null; _cues = const []; _subText = ''; });
    _player.setSubtitleTrack(SubtitleTrack.no());
  }
  /// 補套用 pending 的內嵌字幕: 只有驗證通過才清 pending、才顯示「已開啟」.
  /// 失敗則保留 pending, 由 _verifyMpvSub 重試或下一次 tracks 更新再試.
  Future<void> _applyPendingMpvSub(EmbySubtitleStream s) async {
    if (!mounted || _pendingMpvSub != s) return;
    if (await _selectMatchingMpvSubtitle(s)) {
      if (!mounted || _pendingMpvSub != s) return;
      _pendingMpvSub = null;
      _lastMpvSub = null; _lastMpvTrack = null; _mpvRetryCount = 0;
      setState(() { _activeEmbySub = s; _cues = const []; _subText = '';
        _subDiag = '已套用內嵌字幕: ${s.title} (軌道就緒後對上)'; });
      _showSubBanner('字幕已開啟: ${s.title}');
    }
  }
  /// 套用 mpv 字幕軌並驗證是否真的生效 (可等待、可驗證, 不再吞錯誤).
  /// 只留一路設定: await setSubtitleTrack, 不再與直寫 sid 並發 (兩路並發會互相覆蓋,
  /// 且任一路失敗都被 unawaited + catchError 吞掉, 呼叫方永遠以為成功).
  /// 等 300ms 後讀回 sid, 再設 sub-visibility=yes, 再讀回 sid,
  /// 與 t.id 及 current-tracks/sub/id 交叉核對, 只有一致才算生效.
  Future<bool> _forceMpvSub(SubtitleTrack t) async {
    try {
      await _player.setSubtitleTrack(t);
    } catch (_) {
      return false;
    }
    await Future.delayed(const Duration(milliseconds: 300));
    try {
      final platform = _player.platform as dynamic;
      await platform.setProperty('sub-visibility', 'yes');
      final sid = '${await platform.getProperty('sid')}';
      var cur = '';
      try { cur = '${await platform.getProperty('current-tracks/sub/id')}'; } catch (_) {}
      if (mounted) setState(() => _actualState =
        'sid=$sid 可見=yes 目前字幕軌=${cur.isEmpty ? '?' : cur}');
      return sid == t.id && (cur.isEmpty || cur == t.id);
    } catch (_) {
      return false;
    }
  }
  /// 把播放器核心的實際狀態讀回來寫進診斷 — 「有套用」不等於「真的生效」.
  /// 讀到 sid=no 且仍有未完成的 mpv 選軌嘗試時, 最多再試 2 次 (間隔 500ms / 1s);
  /// 仍失敗則清空 _activeEmbySub、不顯示「字幕已開啟」, 改顯示失敗橫幅.
  Future<void> _verifyMpvSub() async {
    if (!mounted) return;
    String sid = '', vis = '', cur = '';
    try {
      final platform = _player.platform as dynamic;
      sid = '${await platform.getProperty('sid')}';
      vis = '${await platform.getProperty('sub-visibility')}';
      try { cur = '${await platform.getProperty('current-tracks/sub/id')}'; } catch (_) {}
      if (mounted) setState(() => _actualState =
        'sid=$sid 可見=$vis 目前字幕軌=${cur.isEmpty ? '?' : cur}');
    } catch (e) {
      if (mounted) setState(() => _actualState = '狀態讀回失敗: $e');
      return;
    }
    if (sid != 'no') { _mpvRetryCount = 0; return; }
    final retrySub = _lastMpvSub;
    final retryTrack = _lastMpvTrack;
    if (retrySub == null || retryTrack == null) return;
    if (_mpvRetryCount < 2) {
      final delayMs = _mpvRetryCount == 0 ? 500 : 1000;
      _mpvRetryCount++;
      await Future.delayed(Duration(milliseconds: delayMs));
      if (!mounted || _lastMpvSub != retrySub) return;
      if (await _forceMpvSub(retryTrack)) {
        _mpvRetryCount = 0;
        _pendingMpvSub = null;
        _lastMpvSub = null; _lastMpvTrack = null;
        if (mounted) setState(() { _activeEmbySub = retrySub; _cues = const []; _subText = '';
          _subDiag = '已套用內嵌字幕: ${retrySub.title} (重試後生效)'; });
        _showSubBanner('字幕已開啟: ${retrySub.title}');
        return;
      }
      await _verifyMpvSub();
      return;
    }
    // 重試用完仍是 sid=no: 不再假裝已開啟
    _mpvRetryCount = 0;
    _lastMpvSub = null; _lastMpvTrack = null;
    if (mounted) setState(() { _activeEmbySub = null;
      _subDiag = '已選「${retrySub.title}」但播放器未生效 (sid=no)，請重試或換軌'; });
    _showSubBanner('字幕未生效 (sid=no)，請重試或換軌');
  }
  Future<bool> _selectMatchingMpvSubtitle(EmbySubtitleStream s) async {
    final tracks = _subTracks.where((t) => t.id != 'no' && t.id != 'auto').toList();
    if (tracks.isEmpty) return false;
    // 1) 語言/標題評分: mpv 軌帶語言與標題元數據, 對得上就用它 (最可靠)
    SubtitleTrack? best; var bestScore = 0;
    final sl = (s.language ?? '').toLowerCase();
    for (final t in tracks) {
      var score = 0;
      final tl = (t.language ?? '').toLowerCase();
      if (tl.isNotEmpty && sl.isNotEmpty) {
        if (tl == sl) { score += 3; }
        else if (tl.length >= 2 && sl.length >= 2 && tl.substring(0, 2) == sl.substring(0, 2)) { score += 3; }
      }
      final tt = (t.title ?? '').toLowerCase();
      final sc = (s.codec ?? '').toLowerCase();
      if (tt.isNotEmpty && sc.isNotEmpty && tt.contains(sc)) score += 1;
      if (tt.isNotEmpty && tt.length > 2 && s.title.toLowerCase().contains(tt)) score += 1;
      if (score > bestScore) { bestScore = score; best = t; }
    }
    if (best != null && bestScore >= 3) {
      _lastMpvSub = s; _lastMpvTrack = best;
      if (await _forceMpvSub(best)) return true;
    }
    // 2) 位置對應: mpv 只列內嵌軌且順序同容器流序 — 用 Emby「內嵌字幕」子集的位置對
    final embedded = _embySubs.where((e) => !e.isExternal).toList();
    final pos = embedded.indexOf(s);
    if (pos >= 0 && pos < tracks.length) {
      _lastMpvSub = s; _lastMpvTrack = tracks[pos];
      if (await _forceMpvSub(tracks[pos])) return true;
    }
    // 3) mpv 全域軌號與 Emby 流序號差一位的情況
    for (final t in tracks) {
      if (int.tryParse(t.id) == s.index + 1) {
        _lastMpvSub = s; _lastMpvTrack = t;
        if (await _forceMpvSub(t)) return true;
      }
    }
    // 三路都未驗證通過: 交給 _verifyMpvSub 重試 (最多 2 次); 重試成功會設定
    // _activeEmbySub, 以它作為最終結果, 失敗則保留 _lastMpvSub 供下次重試
    _lastMpvSub = s;
    await _verifyMpvSub();
    return _activeEmbySub == s;
  }
  void _showSubtitleSheet() {
    // 開選單當下再讀回一次播放器實際狀態 — 截圖裡的「實際狀態」永遠是最新值, 不受套用時機影響
    unawaited(_verifyMpvSub());
    showModalBottomSheet(context: context, backgroundColor: AppTheme.surface,
      builder: (ctx) => SafeArea(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(16), child: Text('字幕',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
        // 診斷區: 目前字幕載入狀態 (下載路徑/條數/失敗原因), 出問題截圖這裡就知道卡在哪
        Container(margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          padding: const EdgeInsets.all(10), width: double.infinity,
          decoration: BoxDecoration(color: Colors.black38, borderRadius: BorderRadius.circular(8)),
          child: Text(['Tobey Player $kAppVersionLabel',
              '狀態: $_subDiag',
              if (_embyInv.isNotEmpty) 'Emby字幕流: $_embyInv',
              if (_mpvInv.isNotEmpty) '播放器字幕軌: $_mpvInv',
              if (_actualState.isNotEmpty) '實際狀態: $_actualState'].join('\n'),
            style: const TextStyle(color: Colors.white60, fontSize: 12, height: 1.5))),
        ListTile(
          leading: Icon(_activeEmbySub == null && _currentTrack?.subtitle == SubtitleTrack.no()
            ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            color: _activeEmbySub == null && _currentTrack?.subtitle == SubtitleTrack.no()
              ? AppTheme.accent2 : Colors.white38),
          title: const Text('關閉字幕'),
          onTap: () { _clearSubtitles(); Navigator.pop(ctx); }),
        if (_embySubs.isNotEmpty) ...[
          ..._embySubs.map((s) => ListTile(
            leading: Icon(_activeEmbySub == s ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: _activeEmbySub == s ? AppTheme.accent2 : Colors.white38),
            title: Text(s.title),
            subtitle: Text([s.isExternal ? '外掛' : '內嵌', s.language, s.codec]
                .where((e) => e != null && e.isNotEmpty).join(' · '),
              style: const TextStyle(color: Colors.white38, fontSize: 12)),
            onTap: () { Navigator.pop(ctx); _selectEmbySubtitle(s); })),
        ] else ...[
          // 沒有 Emby 字幕流資料時 (例如轉碼播放), 退回 mpv 自己的內嵌軌清單
          ..._subTracks.where((t) => t.id != 'no' && t.id != 'auto').map((t) => ListTile(
            leading: Icon(_activeEmbySub == null && _currentTrack?.subtitle == t
              ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: _activeEmbySub == null && _currentTrack?.subtitle == t ? AppTheme.accent2 : Colors.white38),
            title: Text(t.title ?? t.language ?? '字幕 ${t.id}'),
            subtitle: Text(t.language ?? '', style: const TextStyle(color: Colors.white38, fontSize: 12)),
            onTap: () { setState(() { _activeEmbySub = null; _cues = const []; _subText = ''; });
              _player.setSubtitleTrack(t); Navigator.pop(ctx); })),
          if (_subTracks.where((t) => t.id != 'no' && t.id != 'auto').isEmpty)
            const ListTile(title: Text('此影片沒有可用的字幕',
              style: TextStyle(color: Colors.white54))),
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
    if (mounted) setState(() {
      _embySubs = source.subtitleStreams; _mediaSourceId = source.mediaSourceId;
      _embyInv = source.subtitleStreams.map((s) =>
        '#${s.index} ${s.language ?? '?'} ${s.codec ?? ''}${s.isExternal ? ' 外掛' : ' 內嵌'}${s.isDefault ? ' 預設' : ''}').join(' | ');
    });
    await _player.open(Media(source.url,
      start: widget.item.resumePosition > Duration.zero ? widget.item.resumePosition : null));
    // 自動開字幕 (其他播放器看劇都有字幕的預期): 優先 Emby 標記的預設軌,
    // 其次第一條中文字幕; 只自動開文字型, 選不到就不強開
    final textSubs = source.subtitleStreams.where((s) => s.isTextBased).toList();
    if (mounted) setState(() => _subDiag = source.subtitleStreams.isEmpty
      ? '這一集 Emby 沒有回報任何字幕流'
      : '共 ${source.subtitleStreams.length} 條字幕流 (文字型 ${textSubs.length} 條), 自動選擇中…');
    final allSubs = source.subtitleStreams;
    if (allSubs.isNotEmpty) {
      const zh = {'chi', 'zho', 'chs', 'cht', 'zh', 'zh-cn', 'zh-tw', 'zh-hans', 'zh-hant', 'chinese'};
      bool isZh(EmbySubtitleStream s) =>
        zh.contains((s.language ?? '').toLowerCase()) ||
        s.title.contains('中') || s.title.contains('繁') || s.title.contains('簡') ||
        s.title.toLowerCase().contains('cht') || s.title.toLowerCase().contains('chs');
      // 預設軌最優先 (不分文字/圖形 — 他的片源預設常是 PGS 中文字幕, 其他播放器就是這樣自動顯示的);
      // 其次中文字幕 (文字型優先下載路徑, 圖形型走 mpv 內嵌軌)
      final pick = allSubs.where((s) => s.isDefault).firstOrNull ??
        textSubs.where(isZh).firstOrNull ??
        allSubs.where(isZh).firstOrNull;
      if (pick != null && mounted) {
        await _selectEmbySubtitle(pick, silent: true);
        // 只在驗證通過後顯示橫幅; pending 階段不顯示「已開啟」類文案,
        // 等軌道就緒由 tracks 監聽驗證通過後再顯示; 失敗則顯示失敗橫幅
        if (mounted) {
          if (_activeEmbySub == pick) {
            _showSubBanner('字幕已開啟: ${pick.title}');
          } else if (_pendingMpvSub != pick) {
            _showSubBanner('字幕未生效: $_subDiag');
          }
        }
      }
      else if (mounted) setState(() =>
        _subDiag = '有 ${allSubs.length} 條字幕但未標預設/中文, 請在字幕選單手動選 (選單會顯示載入結果)');
    }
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
    _hideTimer?.cancel();
    _bannerTimer?.cancel();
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
  Widget _circleBtn(IconData icon, String tip, VoidCallback onTap, {double size = 20}) =>
    Material(color: Colors.black54, shape: const CircleBorder(),
      child: IconButton(icon: Icon(icon, color: Colors.white, size: size),
        tooltip: tip, onPressed: () { _pokeControls(); onTap(); }));
  @override Widget build(BuildContext context) {
    final showUi = _controlsVisible && !_recording;
    return Scaffold(backgroundColor: Colors.black,
    body: Stack(children: [
      Center(child: Video(controller: _vc, controls: NoVideoControls)),
      // 字幕自渲染層: 在影片之上、控制層之下。字幕是觀影內容不是按鈕,
      // 錄影時照常顯示 (錄出來也會帶字幕, 與其他播放器一致); 要隱藏的是控制按鈕
      if (_subText.isNotEmpty)
        Positioned(left: 32, right: 32, bottom: showUi ? 96 : 34,
          child: IgnorePointer(child: Center(child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: Colors.black.withOpacity(0.55),
              borderRadius: BorderRadius.circular(6)),
            child: Text(_subText, textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 17.5, height: 1.35,
                fontWeight: FontWeight.w600,
                shadows: [Shadow(color: Colors.black, blurRadius: 4)])))))),
      // 點擊層: 單擊切換控制層顯示 (錄影中換成雙擊停止層)
      if (!_recording) Positioned.fill(child: GestureDetector(
        behavior: HitTestBehavior.opaque, onTap: _toggleControls,
        child: Container(color: Colors.transparent))),
      if (_recording) Positioned.fill(child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: _stopRecording,
        child: Container(color: Colors.transparent))),
      // 字幕狀態橫幅: 起播自動選字幕的結果直接顯示在畫面上 (7 秒後消失), 不用開選單
      if (_subBanner != null && !_recording)
        Positioned(top: 64, left: 0, right: 0, child: IgnorePointer(child: Center(
          child: Container(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(color: Colors.black.withOpacity(0.78),
              borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.subtitles, size: 15, color: Colors.white70),
              const SizedBox(width: 7),
              ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520),
                child: Text(_subBanner!, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12.5))),
            ]))))),
      // 緩衝中轉圈 (控制層隱藏時也看得到)
      if (_buffering && !_recording && !showUi)
        const Center(child: CircularProgressIndicator(color: Colors.white70)),
      if (showUi) ...[
        // 頂欄: 返回+片名 | 速率/音軌/字幕/錄製
        Positioned(top: 0, left: 0, right: 0, child: Container(
          decoration: const BoxDecoration(gradient: LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.black87, Colors.transparent])),
          child: SafeArea(child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 18),
            child: Row(children: [
              _circleBtn(Icons.arrow_back_ios_new, '返回', () => Navigator.of(context).pop()),
              const SizedBox(width: 10),
              Expanded(child: Text(widget.item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600,
                  shadows: [Shadow(color: Colors.black87, blurRadius: 6)]))),
              if (_rate.isNotEmpty) Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                child: Row(children: [const Icon(Icons.arrow_downward, color: Colors.lightGreenAccent, size: 11),
                  const SizedBox(width: 3),
                  Text(_rate, style: const TextStyle(color: Colors.white, fontSize: 11.5))])),
              const SizedBox(width: 8),
              _circleBtn(Icons.audiotrack, '音軌', _showAudioSheet, size: 19),
              const SizedBox(width: 8),
              _circleBtn(Icons.subtitles, '字幕', _showSubtitleSheet, size: 19),
              const SizedBox(width: 8),
              FloatingActionButton.small(
                heroTag: 'record', backgroundColor: Colors.white24,
                onPressed: _toggleRecord,
                child: const Icon(Icons.fiber_manual_record, color: Colors.white)),
            ]))))),
        // 中央: 後退10秒 / 播放暫停 / 前進10秒 (緩衝時改轉圈)
        Center(child: _buffering
          ? const CircularProgressIndicator(color: Colors.white70)
          : Row(mainAxisSize: MainAxisSize.min, children: [
              _circleBtn(Icons.replay_10, '後退 10 秒', () {
                final t = _pos - const Duration(seconds: 10);
                _player.seek(t < Duration.zero ? Duration.zero : t);
              }, size: 30),
              const SizedBox(width: 34),
              Material(color: Colors.black54, shape: const CircleBorder(),
                child: IconButton(
                  iconSize: 44,
                  icon: Icon(_playing ? Icons.pause : Icons.play_arrow, color: Colors.white),
                  onPressed: () { _pokeControls(); _player.playOrPause(); })),
              const SizedBox(width: 34),
              _circleBtn(Icons.forward_10, '前進 10 秒', () {
                final t = _pos + const Duration(seconds: 10);
                _player.seek(_dur > Duration.zero && t > _dur ? _dur : t);
              }, size: 30),
            ])),
        // 底欄: 時間 / 進度條 / 總長
        Positioned(bottom: 0, left: 0, right: 0, child: Container(
          decoration: const BoxDecoration(gradient: LinearGradient(
            begin: Alignment.bottomCenter, end: Alignment.topCenter,
            colors: [Colors.black87, Colors.transparent])),
          child: SafeArea(child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(children: [
              Text(_fmt(_pos), style: const TextStyle(color: Colors.white, fontSize: 12.5)),
              Expanded(child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                  activeTrackColor: Colors.redAccent, inactiveTrackColor: Colors.white30,
                  thumbColor: Colors.redAccent),
                child: Slider(
                  value: _dur > Duration.zero
                    ? (_pos.inMilliseconds / _dur.inMilliseconds).clamp(0.0, 1.0) : 0.0,
                  onChanged: _dur > Duration.zero ? (v) {
                    _pokeControls();
                    _player.seek(Duration(milliseconds: (v * _dur.inMilliseconds).round()));
                  } : null))),
              Text(_fmt(_dur), style: const TextStyle(color: Colors.white, fontSize: 12.5)),
            ]))))),
      ],
    ]));
  }
}
void unawaited(Future<void> f) {}
