import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:path_provider/path_provider.dart';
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
  // 單飛守衛 + 總預算 + 代際：同一時刻只有一條選軌鏈在跑；每個新選軌
  // （自動/手動/換軌/清字幕）代際 +1、預算歸零，舊鏈看到代際不符即退出；
  // 總嘗試（含 _tryApplyMpvSub 每次完整三路）上限 6 次，用完清 pending、
  // 顯示失敗橫幅，不再保留 pending——舊邏輯失敗保留 pending、tracks
  // 事件每次都重入，是重試風暴的來源。
  // 第五輪把上限從 3 提到 6、重試間隔拉到 2 秒（總窗口約 20 秒）：真機
  // 第四輪 3 次嘗試全落在起播頭幾秒、讀回恆為 sid=no，而本地 mpv 0.37
  // 同構實測同樣的寫法在播放穩定後立即生效，疑似頭幾秒的初始載入 /
  // 續播 seek 窗口會吞掉 sid 寫入；拉長窗口讓補套能跨出這個窗口，
  // 成功即停，不會變回第一輪的重試風暴（單飛 + 代際都還在）。
  static const int _kMpvMaxAttempts = 6;
  int _mpvAttemptCount = 0;
  int _mpvGeneration = 0;
  bool _mpvApplying = false;
  Timer? _mpvRetryTimer; // 唯一延遲重試定時器：可取消，成功/失敗收尾/換軌時取消
  // 探測獨立計數：軌道清單未到（track-list 為空）時用 Emby index+1 直接
  // 探測 sid，這時 sid 讀回只是屬性回顯、不是真的選中了軌道（真機假成功
  // 的來源），所以探測不燒正式預算 _mpvAttemptCount、失敗不清 pending，
  // 只以本計數有界等待（約 8 次 ×（300ms 驗證 + 2 秒重試間隔）≈ 18 秒），
  // 逾時才收尾失敗；軌道到齊後由 tracks 監聽重置兩組計數，以完整預算
  // 走匹配路徑。
  static const int _kMpvMaxProbes = 8;
  int _mpvProbeCount = 0;
  // 已驗證套用成功的 mpv 字幕軌 id：_onMpvSubApplied 清 _lastMpvTrack
  // 之前先捕獲，供 tracks 事件時自愈復查比對 sid（見 _recheckAppliedMpvSub）。
  String? _appliedMpvTrackId;
  bool _mpvRechecking = false; // 自愈復查單飛守衛
  String _trackListRaw = ''; // 直接讀回的 mpv track-list 原始值（診斷用，截斷顯示）
  String _lastMpvTrackIds = ''; // 上次 tracks 事件的軌道 id 集合簽名
  String _mpvAttempts = ''; // 每次選軌嘗試記錄（候選 id → 讀回 sid），供診斷區顯示
  String _mpvError = ''; // 最近一次 mpv 錯誤（stream.error）
  final List<String> _mpvLogLines = []; // mpv 日誌節選（選軌/字幕相關行 + warn/error），供診斷區顯示
  bool _seek403Seen = false; // 日誌裡出現過 seek 失敗 / HTTP 403（直鏈拒絕 Range 請求）
  int _fallbackStage = 0; // 退路層級: 0 未觸發 / 1 已關 seek 串流重開 / 2 已改走 Emby 伺服器串流
  String _fallbackStatus = ''; // 退路狀態（診斷區獨立一行, 不寫 _subDiag 以免被字幕狀態覆寫）
  Timer? _fallbackTimer;
  bool _isDirectPlay = false; // 本次播放是 DirectPlay 還是轉碼/HLS（診斷用）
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
  // 螢幕鎖定: 鎖定後隱藏全部控制, 點畫面不切換控制層, 只切換解鎖鈕顯示
  bool _locked = false;
  bool _lockBtnVisible = false;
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
    // libass: true — 開啟 mpv 的 libass 字幕渲染；未開時 media_kit 初始化會把
    // sub-visibility 設成 no（真機診斷：sid=auto、可見=no），PGS 內嵌軌就算
    // 選上也看不到，是獨立於選軌的第二重阻斷。
    _player = Player(configuration: const PlayerConfiguration(
      libass: true, bufferSize: 32 * 1024 * 1024,
      // 第五輪：開 info 日誌並把選軌相關行抓進診斷區（見下方 stream.log
      // 監聽）——真機 sid 寫不進去時，mpv 日誌會直接寫明它做了什麼
      // 選軌、為什麼失敗，不再只靠 App 側讀回猜。
      logLevel: MPVLogLevel.info));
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
      // 只有驗證通過才清 pending、才顯示「已開啟」。
      // 注意：mpv 每次改選都會觸發 track-list 變更事件，media_kit 就會再發
      // 一次 tracks——若每次事件都重入選軌，setSubtitleTrack → 選中標記
      // 移動 → 新事件 → 再選軌，就形成回路。只在軌道 id 集合真正變化時
      // 才觸發一次補套用（選中標記移動不改變 id 集合）。
      final sig = t.subtitle.where((x) => x.id != 'no' && x.id != 'auto')
        .map((x) => x.id).join(',');
      final idsChanged = sig != _lastMpvTrackIds;
      // 軌道集合從空變非空 = 新階段：正式預算與探測計數都歸零，pending
      // 的補套用以完整預算走匹配路徑，不被探測階段的等待拖累。
      final tracksArrived = _lastMpvTrackIds.isEmpty && sig.isNotEmpty;
      _lastMpvTrackIds = sig;
      if (tracksArrived) {
        _mpvAttemptCount = 0;
        _mpvProbeCount = 0;
      }
      final pending = _pendingMpvSub;
      if (pending != null && idsChanged && t.subtitle.isNotEmpty) {
        unawaited(_applyPendingMpvSub(pending));
      }
      // 自愈復查：沒有 pending、但已有套用成功的內嵌字幕時，軌道集合
      // 變化可能意味著 mpv 把 sid 寫回了（套用未保住），讀回比對補套。
      if (pending == null && idsChanged) {
        unawaited(_recheckAppliedMpvSub());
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
    // mpv 錯誤上報：舊版完全沒監聽 stream.error，mpv 開 URL 失敗
    // （401/404/超時/轉碼失敗）時 App 只會黑屏 + 播放中狀態，無法定位。
    // 只寫進診斷區，不彈橫幅。
    _player.stream.error.listen((e) {
      if (!mounted) return;
      final msg = '$e';
      if (msg.isEmpty) return;
      final route = _isDirectPlay ? 'DirectPlay' : '轉碼/HLS';
      if (mounted) setState(() => _mpvError = '$route: $msg');
    });
    // mpv 日誌節選：只留選軌/字幕相關行與 warn/error（info 級全量太吵），
    // 不 setState（避免高頻日誌觸發重建），開字幕選單時直接讀本列表。
    _player.stream.log.listen((log) {
      final text = log.text.trim();
      if (text.isEmpty) return;
      final lower = text.toLowerCase();
      final keep = log.level == 'error' || log.level == 'warn' ||
        lower.contains('sub') || lower.contains('sid') ||
        lower.contains('track') || lower.contains('pgs') ||
        lower.contains('decode') || lower.contains('select');
      if (!keep) return;
      if (text.contains('Seek failed') || text.contains('403 Forbidden')) _seek403Seen = true;
      _mpvLogLines.add('[${log.level}/${log.prefix}] $text');
      if (_mpvLogLines.length > 30) _mpvLogLines.removeAt(0);
    });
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
  void _lockScreen() {
    _hideTimer?.cancel();
    setState(() { _locked = true; _lockBtnVisible = false; _controlsVisible = false; });
  }
  void _unlockScreen() {
    setState(() { _locked = false; _lockBtnVisible = false; });
    _pokeControls();
  }
  // 鎖定中點畫面: 切換解鎖鈕顯示 (點一下出現, 再點空白處收起),
  // 解鎖鈕出現後不自動消失, 等用戶點它解鎖
  void _pokeLockBtn() {
    setState(() => _lockBtnVisible = !_lockBtnVisible);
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
    // 新一次選軌：舊的異步重試鏈作廢（代際 +1、預算歸零、取消待定定時器）。
    _mpvGeneration++;
    _mpvAttemptCount = 0;
    _mpvProbeCount = 0;
    _appliedMpvTrackId = null; // 新選擇取代先前套用結果，自愈復查不再對舊軌比對
    _mpvAttempts = '';
    _mpvRetryTimer?.cancel(); _mpvRetryTimer = null;
    // _activeEmbySub 只在驗證通過後才賦值: 選中意圖不等於實際生效,
    // 避免單選框 / 橫幅先顯示已開啟、實際 sid 卻是 no
    // 圖形字幕（PGS 等）絕不走 SRT 下載：isTextBased=false 時不進下載分支，
    // 直接走下方 mpv 內嵌軌；下載失敗橫幅只在文字軌時才可能出現。
    setState(() { _subDiag = s.isTextBased ? '下載中: ${s.title}…' : '已選「${s.title}」，對應播放器內嵌軌…'; });
    if (s.isTextBased && _client != null && _mediaSourceId != null) {
      try {
        final cands = await _client!.fetchSubtitleCandidates(
          itemId: widget.item.id, mediaSourceId: _mediaSourceId!, stream: s);
        for (final c in cands) {
          final cues = parseSubtitles(c.text);
          if (cues.isNotEmpty) {
            _mpvRetryTimer?.cancel(); _mpvRetryTimer = null;
            _pendingMpvSub = null;
            _lastMpvSub = null; _lastMpvTrack = null; _mpvAttemptCount = 0;
            await _player.setSubtitleTrack(SubtitleTrack.no()); // 關掉 mpv 字幕防雙重顯示
            if (mounted) setState(() { _activeEmbySub = s; _cues = cues; _subText = cueTextAt(cues, _pos);
              _subDiag = '已載入 (${c.label}): 共 ${cues.length} 條'; });
            // 起播自動選中的文字軌：成功也在這裡顯示橫幅（_initPlayback
            // 不再 await，不再由它代發橫幅）。
            if (silent) _showSubBanner('字幕已開啟: ${s.title}');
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
    // 圖形字幕（PGS 等）或內嵌文字軌下載失敗後退回 mpv 內嵌軌。
    // 注意：外掛文字軌沒有內嵌軌可退，下載失敗就是最終結果（不進 mpv 分支）。
    var ok = false;
    if (!s.isExternal || !s.isTextBased) {
      // 軌道清單還沒到也不再干等 2.5 秒：直接進統一入口，裡面會用 Emby
      // index+1 構造候選 sid 直接探測（見 _tryApplyMpvSub），一次就能
      // 區分「流裡根本無軌（轉碼）」vs「Dart 軌道流沒送達」。
      // pending 照常記下，軌道到齊時 tracks 監聽還會補套用。
      _pendingMpvSub = s;
      _lastMpvSub = s;
      if (mounted) setState(() =>
        _subDiag = '已選「${s.title}」，正在探測播放器字幕軌…');
      ok = await _tryApplyMpvSub(s);
    }
    // 成功時的 _activeEmbySub / 橫幅已由 _onMpvSubApplied 處理，這裡不再重複顯示。
    // 失敗時若還有延遲重試在排隊（pending 仍在或定時器還在），不彈 SnackBar，等最終結果。
    if (!ok && !silent && mounted && _pendingMpvSub != s && _mpvRetryTimer == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_subDiag)));
    }
  }
  void _clearSubtitles() {
    _mpvGeneration++;
    _mpvRetryTimer?.cancel(); _mpvRetryTimer = null;
    _pendingMpvSub = null;
    _lastMpvSub = null; _lastMpvTrack = null; _mpvAttemptCount = 0; _mpvProbeCount = 0;
    _appliedMpvTrackId = null; _mpvAttempts = '';
    setState(() { _activeEmbySub = null; _cues = const []; _subText = ''; });
    _player.setSubtitleTrack(SubtitleTrack.no());
  }
  /// 補套用 pending 的內嵌字幕：走統一的單飛入口，成功/失敗的收尾都在裡面。
  Future<void> _applyPendingMpvSub(EmbySubtitleStream s) async {
    if (!mounted || _pendingMpvSub != s) return;
    await _tryApplyMpvSub(s);
  }

  /// 讀回 mpv track-list 原始值寫進診斷區（截斷 600 字）。第五輪抽成
  /// 共用方法：舊版只在「軌道未到」分支裡讀一次，開播早期讀到的 []
  /// 就凍結在診斷區裡，軌道到齊後也不刷新，一直誤導判斷（第四輪截圖
  /// 軌道明明有 5 條、track-list 還顯示 []）；現在選單打開時也會重讀。
  Future<void> _refreshTrackListRaw() async {
    try {
      final platform = _player.platform as dynamic;
      final raw = '${await platform.getProperty('track-list')}';
      if (mounted) {
        setState(() => _trackListRaw =
          raw.length > 600 ? '${raw.substring(0, 600)}…' : raw);
      }
    } catch (_) {}
  }

  /// 選軌唯一入口（單飛守衛 + 總預算 + 代際）：_initPlayback、tracks 監聽、
  /// 延遲重試三路觸發源全部走這裡，不再各自直接調 _selectMatchingMpvSubtitle。
  /// - 軌道未到（_subTracks 空）：不再干等，直接探測——用 Emby index+1 構造
  ///   候選 sid（預設軌 #2 → sid=3）直接調 setSubtitleTrack 並讀回驗證，
  ///   同時把 mpv 的 track-list 原始值讀回寫進診斷區。但探測走獨立計數
  ///   （_mpvProbeCount，上限 _kMpvMaxProbes）：track-list 為空時 sid 讀回
  ///   只是屬性回顯、驗證必然不過（見 _forceMpvSub 的 cur 規則），探測
  ///   失敗不清 pending、不走失敗收尾，只記錄並等下一次重試/軌道事件；
  ///   探測逾時才以「播放器軌道未就緒」收尾失敗；
  /// - 軌道已到：走匹配路徑，計入正式預算（_mpvAttemptCount，上限
  ///   _kMpvMaxAttempts），預算用完直接收尾失敗，不再嘗試；
  /// - 失敗：由 _verifyMpvSub 讀回實際狀態，預算還有就約一次延遲重試，
  ///   否則收尾失敗。重試永遠是「延遲定時器觸發」，不遞歸、不立即重入。
  Future<bool> _tryApplyMpvSub(EmbySubtitleStream s) async {
    if (!mounted) return false;
    final gen = _mpvGeneration;
    if (_mpvApplying) return false; // 單飛：已有鏈在跑，本次觸發丟棄（之後的事件/定時器會再觸發）
    // 軌道清單還沒送到 Dart（真機診斷：_subTracks 始終為空、_forceMpvSub
    // 一次都沒執行過）：先把 mpv 的 track-list 原始值讀回寫進診斷區。
    final tracksEmpty =
      _subTracks.where((t) => t.id != 'no' && t.id != 'auto').isEmpty;
    if (tracksEmpty) {
      await _refreshTrackListRaw();
    }
    if (tracksEmpty) {
      // 探測逾時收尾：軌道持續不到（約 13 秒）才判失敗、清 pending 並
      // 顯示診斷；在那之前探測失敗一律不清 pending、不走失敗收尾。
      if (_mpvProbeCount >= _kMpvMaxProbes) {
        await _finalizeMpvFailure(s, '播放器軌道未就緒（探測等待逾時）');
        return false;
      }
    } else if (_mpvAttemptCount >= _kMpvMaxAttempts) {
      await _finalizeMpvFailure(s, '已達重試上限 ($_kMpvMaxAttempts 次)');
      return false;
    }
    _mpvApplying = true;
    if (tracksEmpty) {
      _mpvProbeCount++;
    } else {
      _mpvAttemptCount++;
    }
    try {
      _lastMpvSub = s;
      final bool ok;
      if (tracksEmpty) {
        // 直接探測：Dart 側沒有軌道可對，用 Emby 流序號 +1 當 mpv 全域軌號。
        // media_kit 1.2.x 的 SubtitleTrack 要求 id/title/language 三個位置
        // 參數，只傳 id 編譯失敗；title/language 取自 Emby 流信息。
        final probe = SubtitleTrack('${s.index + 1}', s.title, s.language);
        _lastMpvTrack = probe;
        ok = await _forceMpvSub(probe);
      } else {
        ok = await _selectMatchingMpvSubtitle(s);
      }
      if (!mounted || gen != _mpvGeneration) return false;
      if (ok) {
        _onMpvSubApplied(s);
        return true;
      }
      await _verifyMpvSub();
      return _activeEmbySub == s;
    } finally {
      _mpvApplying = false;
    }
  }

  /// 約一次延遲重試：舊定時器先取消（同一時刻只有一個待定重試）；回調時
  /// 檢查代際與「仍是本次選軌」，換軌/清字幕/成功後就不會再跑。
  void _scheduleMpvRetry(EmbySubtitleStream s, Duration delay) {
    if (!mounted) return;
    if (_mpvAttemptCount >= _kMpvMaxAttempts) return; // 預算用完不再約
    final gen = _mpvGeneration;
    _mpvRetryTimer?.cancel();
    _mpvRetryTimer = Timer(delay, () {
      if (!mounted || gen != _mpvGeneration) return;
      if (_lastMpvSub != s) return;
      if (_pendingMpvSub != null && _pendingMpvSub != s) return;
      unawaited(_tryApplyMpvSub(s).then((_) {}));
    });
  }

  /// 選軌成功收尾：取消待定重試、清 pending/上次候選、顯示「已開啟」橫幅。
  void _onMpvSubApplied(EmbySubtitleStream s) {
    _mpvRetryTimer?.cancel(); _mpvRetryTimer = null;
    _pendingMpvSub = null;
    // 清 _lastMpvTrack 之前先捕獲已套用的軌道 id：自愈復查靠它跟之後
    // 讀回的 sid 比對（_lastMpvTrack 本身在這裡就被清掉，不能兼用）。
    _appliedMpvTrackId = _lastMpvTrack?.id;
    _mpvProbeCount = 0;
    _lastMpvSub = null; _lastMpvTrack = null;
    if (mounted) {
      setState(() { _activeEmbySub = s; _cues = const []; _subText = '';
        _subDiag = '已套用內嵌字幕: ${s.title}'; });
      _showSubBanner('字幕已開啟: ${s.title}');
    }
  }

  /// 自愈復查（獨立輕量版，不走 _verifyMpvSub）：已套用成功的內嵌字幕，
  /// 若 mpv 之後把 sid 寫回 no/auto（初始載入未保住、軌道清單變更等），
  /// tracks 事件 idsChanged 時讀回 sid 與 _appliedMpvTrackId 比對，不符
  /// 就重跑統一入口補套。不能用 _verifyMpvSub 做這件事：它依賴
  /// _lastMpvTrack（成功後已清 null），會誤判「無可重試的候選軌」走
  /// 失敗收尾，把好狀態拆掉。
  Future<void> _recheckAppliedMpvSub() async {
    if (_mpvRechecking) return;
    final s = _activeEmbySub;
    final appliedId = _appliedMpvTrackId;
    if (s == null || appliedId == null) return;
    if (_pendingMpvSub != null || _mpvApplying) return;
    _mpvRechecking = true;
    try {
      final gen = _mpvGeneration;
      String sid = '';
      try {
        final platform = _player.platform as dynamic;
        sid = '${await platform.getProperty('sid')}';
      } catch (_) { return; }
      if (!mounted || gen != _mpvGeneration) return;
      // 讀回期間選擇已變（換軌/清字幕/新套用）就不動。
      if (_activeEmbySub != s || _appliedMpvTrackId != appliedId) return;
      if (_pendingMpvSub != null || _mpvApplying) return;
      if (sid == appliedId) return; // 仍生效，不動
      // sid 已被寫回：重新記 pending 並走統一入口補套。這是外部變化
      // 觸發的新階段，預算重置；仍有界——補套最終失敗會走失敗收尾、
      // 清掉 _appliedMpvTrackId，復查不會無限重入。
      _pendingMpvSub = s;
      _lastMpvSub = s;
      _mpvAttemptCount = 0;
      _mpvProbeCount = 0;
      await _tryApplyMpvSub(s);
    } finally {
      _mpvRechecking = false;
    }
  }

  /// 選軌最終失敗收尾：取消待定重試、清 pending（不再保留，避免 tracks
  /// 事件無限重入）、預算標記耗盡、顯示失敗橫幅與診斷原因。
  /// 失敗橫幅/診斷帶實測值，不再寫死 (sid=no)：實測 sid 可能是 auto/no/
  /// 數字；讀不到時才退回上次讀回的 _actualState。
  Future<void> _finalizeMpvFailure(EmbySubtitleStream? s, String reason) async {
    _mpvRetryTimer?.cancel(); _mpvRetryTimer = null;
    _mpvAttemptCount = _kMpvMaxAttempts; // 標記預算耗盡，遲到的定時器不再約重試
    if (s != null && _pendingMpvSub == s) _pendingMpvSub = null;
    _lastMpvSub = null; _lastMpvTrack = null;
    _appliedMpvTrackId = null; // 已無套用中的內嵌字幕，自愈復查停用
    var sid = '', cur = '';
    try {
      final platform = _player.platform as dynamic;
      sid = '${await platform.getProperty('sid')}';
      try { cur = '${await platform.getProperty('current-tracks/sub/id')}'; } catch (_) {}
    } catch (_) {}
    final state = sid.isEmpty
      ? (_actualState.isEmpty ? 'sid=?' : _actualState)
      : 'sid=$sid 目前字幕軌=${cur.isEmpty ? '?' : cur}';
    if (mounted && s != null) {
      setState(() { _activeEmbySub = null;
        _subDiag = '已選「${s.title}」但播放器未生效（$state），請重試或換軌（$reason）'; });
      _showSubBanner('字幕未生效（$state），請重試或換軌');
    }
  }

  /// 記錄一次選軌嘗試（候選軌 id → 讀回結果），只留最近 4 條，供診斷區顯示。
  /// 真機上 sid 仍為 no 時，這裡能區分「選錯軌」「軌對但 mpv 不認」「軌根本沒到」。
  void _recordMpvAttempt(SubtitleTrack t, String result) {
    // 編號 = 正式嘗試 + 探測次數（同一選擇內兩者不會同時增長：探測只在
    // 軌道未到時跑，匹配只在軌道到齊後跑，且到齊時兩組計數都重置）。
    final line = '試#${_mpvAttemptCount + _mpvProbeCount}: 候選 ${t.id}'
      '(${(t.language ?? '').isEmpty ? '?' : t.language}/${(t.title ?? '').isEmpty ? '?' : t.title}) → $result';
    final lines = (_mpvAttempts.isEmpty ? <String>[] : _mpvAttempts.split('\n'))
      ..add(line);
    _mpvAttempts = lines.length > 4 ? lines.sublist(lines.length - 4).join('\n') : lines.join('\n');
  }
  /// 套用 mpv 字幕軌並驗證是否真的生效 (可等待、可驗證, 不再吞錯誤).
  /// 先 await setSubtitleTrack，等 300ms 後讀回 sid，與 t.id 及
  /// current-tracks/sub/id 交叉核對：sid 與 cur 都等於 t.id 才算生效。
  /// cur 為空表示 mpv 裡根本還沒有這條軌，sid 只是屬性回顯（軌道未到
  /// 時探測的假成功就是這樣來的），一律不算成功。
  /// 第五輪：setSubtitleTrack 讀回未生效時，串行補一槍平台直寫 sid 再
  /// 驗一次（不是舊版的兩路並發——那會互相覆蓋且吞錯；這裡前一路已
  /// 讀回確認失敗才補第二路，兩條路有一條通即可）。
  Future<bool> _forceMpvSub(SubtitleTrack t) async {
    try {
      await _player.setSubtitleTrack(t);
    } catch (e) {
      _recordMpvAttempt(t, 'setSubtitleTrack 拋錯: $e');
      return false;
    }
    await Future.delayed(const Duration(milliseconds: 300));
    try {
      final platform = _player.platform as dynamic;
      await platform.setProperty('sub-visibility', 'yes');
      // 讀回 [sid, cur, vis]：vis 實測不硬編碼（未開 libass 時 media_kit
      // 初始化會把 sub-visibility 設成 no，寫 yes 後讀回仍可能是 no）。
      Future<List<String>> readState() async {
        final sid = '${await platform.getProperty('sid')}';
        var cur = '', vis = '';
        try { cur = '${await platform.getProperty('current-tracks/sub/id')}'; } catch (_) {}
        try { vis = '${await platform.getProperty('sub-visibility')}'; } catch (_) {}
        return [sid, cur, vis];
      }
      var state = await readState();
      var ok = state[0] == t.id && state[1] == t.id;
      var via = '';
      if (!ok && t.id != 'no' && t.id != 'auto') {
        // 串行補槍：直寫 sid 後再讀回驗一次（見上方 doc 註解）。
        try {
          await platform.setProperty('sid', t.id);
          via = ' +直寫sid';
          await Future.delayed(const Duration(milliseconds: 300));
          state = await readState();
          ok = state[0] == t.id && state[1] == t.id;
        } catch (_) {}
      }
      final sid = state[0], cur = state[1], vis = state[2];
      if (mounted) setState(() => _actualState =
        'sid=$sid 可見=${vis.isEmpty ? '?' : vis} 目前字幕軌=${cur.isEmpty ? '?' : cur}');
      // 嘗試記錄帶 cur：截圖能區分「sid 屬性回顯成功」與「真有軌道被選中」。
      final curText = cur.isEmpty ? '?' : cur;
      _recordMpvAttempt(t, ok ? 'sid=$sid cur=$curText 已生效$via' : 'sid=$sid cur=$curText 未生效$via');
      return ok;
    } catch (e) {
      _recordMpvAttempt(t, '狀態讀回拋錯: $e');
      return false;
    }
  }
  /// 把播放器核心的實際狀態讀回來寫進診斷 — 「有套用」不等於「真的生效」。
  /// 只有 sid == 本次預期軌 id 才算成功（見下方）；讀到 auto/no 或別的軌時，
  /// allowRetry=true 才考慮重試，且重試前先校驗：
  /// 必須有上次試過的候選軌（_lastMpvTrack，非 null）、該軌仍在當前
  /// _subTracks 列表裡、且仍是本次選軌（_lastMpvSub / pending 一致），
  /// 否則直接收尾失敗——舊版在 fallthrough 只寫 _lastMpvSub 不寫
  /// _lastMpvTrack，會拿上一集/上一次的舊軌重試。
  /// 重試只約一次延遲定時器（_scheduleMpvRetry），不遞歸、不立即重入；
  /// 預算用完直接收尾失敗、清 pending。
  /// 字幕選單打開時用 allowRetry:false，只讀狀態，不觸發重試/橫幅。
  Future<void> _verifyMpvSub({bool allowRetry = true}) async {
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
    // 只有 sid 與 cur（current-tracks/sub/id）都等於本次預期軌 id 才算
    // 成功：'auto' 表示 mpv 從未被寫入 sid，'no' 表示未選軌，選上別的軌
    // 也不是本次選軌的成功——舊版 sid != 'no' 就認領，會把 auto 誤認成
    // 成功；cur 為空時 sid 只是屬性回顯（軌道根本還沒進 mpv），同樣不算
    // 成功，否則會繞過 _forceMpvSub 的 cur 規則、重現探測假成功。
    final expectedId = _lastMpvTrack?.id;
    if (expectedId != null && sid == expectedId && cur == expectedId) {
      final adopted = _lastMpvSub;
      if (adopted != null && allowRetry) _onMpvSubApplied(adopted);
      return;
    }
    if (!allowRetry) return;
    final retrySub = _lastMpvSub;
    final retryTrack = _lastMpvTrack;
    if (retrySub == null || retryTrack == null) {
      await _finalizeMpvFailure(retrySub, '無可重試的候選軌');
      return;
    }
    if (_pendingMpvSub != null && _pendingMpvSub != retrySub) {
      await _finalizeMpvFailure(retrySub, '已換成其他字幕');
      return;
    }
    if (!_subTracks.any((t) => t.id == retryTrack.id)) {
      // 候選軌已不在當前列表：清掉舊軌，讓下一次重跑三路重新匹配，
      // 而不是拿舊軌再試一次。
      _lastMpvTrack = null;
    }
    if (_mpvAttemptCount >= _kMpvMaxAttempts) {
      await _finalizeMpvFailure(retrySub, '已達重試上限 ($_kMpvMaxAttempts 次)');
      return;
    }
    // 第五輪：重試間隔 800ms → 2 秒，配合預算 6 次把補套窗口拉到
    // 約 20 秒，跨出起播初始載入窗口（見 _kMpvMaxAttempts 註解）。
    _scheduleMpvRetry(retrySub, const Duration(seconds: 2));
  }

  /// 語言碼歸一化：ISO 639-2 的中文有 bibliographic 'chi' 與 terminologic
  /// 'zho' 兩種寫法，Emby 與 mpv 可能各用一種；不歸一化打分路永遠對不上
  /// （'ch' vs 'zh' 前兩位也不一樣）。只歸一中文系，其餘原樣小寫。
  String _normLang(String? l) {
    final v = (l ?? '').toLowerCase().trim();
    if (v.isEmpty || v == 'und') return '';
    const zh = {'chi', 'zho', 'zh', 'zh-cn', 'zh-tw', 'zh-hans', 'zh-hant', 'chs', 'cht', 'chinese', 'cmn'};
    if (zh.contains(v)) return 'zh';
    return v;
  }

  Future<bool> _selectMatchingMpvSubtitle(EmbySubtitleStream s) async {
    final tracks = _subTracks.where((t) => t.id != 'no' && t.id != 'auto').toList();
    if (tracks.isEmpty) return false;
    // 1) 語言/標題評分: mpv 軌帶語言與標題元數據, 對得上就用它 (最可靠)
    SubtitleTrack? best; var bestScore = 0;
    SubtitleTrack? lastTried; // 本次三路實際試過的最後一條候選軌（供重試校驗；三路都沒試過則為 null）
    final sl = _normLang(s.language);
    for (final t in tracks) {
      var score = 0;
      final tl = _normLang(t.language);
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
      _lastMpvSub = s; _lastMpvTrack = best; lastTried = best;
      if (await _forceMpvSub(best)) return true;
    }
    // 2) 位置對應: mpv 只列內嵌軌且順序同容器流序 — 用 Emby「內嵌字幕」子集的位置對
    final embedded = _embySubs.where((e) => !e.isExternal).toList();
    var pos = embedded.indexOf(s);
    if (pos < 0) pos = embedded.indexWhere((e) => e.index == s.index);
    if (pos >= 0 && pos < tracks.length) {
      _lastMpvSub = s; _lastMpvTrack = tracks[pos]; lastTried = tracks[pos];
      if (await _forceMpvSub(tracks[pos])) return true;
    }
    // 3) mpv 全域軌號與 Emby 流序號差一位的情況
    for (final t in tracks) {
      if (int.tryParse(t.id) == s.index + 1) {
        _lastMpvSub = s; _lastMpvTrack = t; lastTried = t;
        if (await _forceMpvSub(t)) return true;
      }
    }
    // 三路都未驗證通過：不在這裡重試（重試決策統一在 _tryApplyMpvSub /
    // _verifyMpvSub，只約一次延遲重試）。記錄最後試過的候選軌供重試校驗；
    // 若三路連候選都沒試過，_lastMpvTrack 置 null，_verifyMpvSub 會直接
    // 收尾失敗，不拿上一集/上一次的舊軌重試。
    _lastMpvSub = s;
    _lastMpvTrack = lastTried;
    if (lastTried == null && mounted) {
      setState(() => _subDiag =
        '在播放器軌道列表中找不到與「${s.title}」對應的軌（播放器軌：${_mpvInv.isEmpty ? '無' : _mpvInv}）');
    }
    return false;
  }
  void _showSubtitleSheet() {
    // 開選單當下再讀回一次播放器實際狀態 — 截圖裡的「實際狀態」永遠是最新值, 不受套用時機影響
    // 只讀：不觸發重試、不彈橫幅（舊版這裡 unawaited(_verifyMpvSub()) 會消耗重試預算甚至收尾失敗）。
    // 第五輪：track-list 原始值也在開選單時重讀（舊版只有開播早期快照）。
    unawaited(_verifyMpvSub(allowRetry: false));
    unawaited(_refreshTrackListRaw());
    // 選單內容改成即時刷新（StatefulBuilder + 每 2 秒重建）: 舊版 builder 只在
    // 開啟當下跑一次, 診斷區是開啟瞬間的快照 — 退路在開啟後才觸發的話截圖
    // 永遠看不到, 還會被誤判成「沒觸發」（#71 實測的證據盲點）。
    Timer? sheetTimer;
    showModalBottomSheet(context: context, backgroundColor: AppTheme.surface,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setModalState) {
        sheetTimer ??= Timer.periodic(const Duration(seconds: 2),
          (_) { if (ctx.mounted) setModalState(() {}); });
        return SafeArea(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(16), child: Text('字幕',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
        // 診斷區: 目前字幕載入狀態 (下載路徑/條數/失敗原因), 出問題截圖這裡就知道卡在哪
        Container(margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          padding: const EdgeInsets.all(10), width: double.infinity,
          decoration: BoxDecoration(color: Colors.black38, borderRadius: BorderRadius.circular(8)),
          child: Text(['Tobey Player $kAppVersionLabel',
              '狀態: $_subDiag',
              '路線: ${_isDirectPlay ? 'DirectPlay' : '轉碼/HLS'}',
              if (_fallbackStatus.isNotEmpty) '退路: $_fallbackStatus',
              if (_embyInv.isNotEmpty) 'Emby字幕流: $_embyInv',
              if (_mpvInv.isNotEmpty) '播放器字幕軌: $_mpvInv',
              if (_trackListRaw.isNotEmpty) '播放器 track-list: $_trackListRaw',
              if (_actualState.isNotEmpty) '實際狀態: $_actualState',
              if (_mpvError.isNotEmpty) '播放器錯誤: $_mpvError',
              if (_mpvLogLines.isNotEmpty) '播放器日誌:\n${_mpvLogLines.join('\n')}',
              if (_mpvAttempts.isNotEmpty) '選軌嘗試:\n$_mpvAttempts'].join('\n'),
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
      ])));
      })).whenComplete(() => sheetTimer?.cancel());
  }
  /// 自動選軌的挑選規則（第五輪抽出：open 前預置 sid 與 open 後套用共用
  /// 同一份，避免兩處規則漂移）：預設軌最優先（不分文字/圖形——片源
  /// 預設常是 PGS 中文字幕，其他播放器就是這樣自動顯示的）；其次中文
  /// 文字軌（走下載路徑）；再其次任意中文字幕（圖形型走 mpv 內嵌軌）。
  EmbySubtitleStream? _pickAutoSubtitle(List<EmbySubtitleStream> allSubs) {
    if (allSubs.isEmpty) return null;
    const zh = {'chi', 'zho', 'chs', 'cht', 'zh', 'zh-cn', 'zh-tw', 'zh-hans', 'zh-hant', 'chinese'};
    bool isZh(EmbySubtitleStream s) =>
      zh.contains((s.language ?? '').toLowerCase()) ||
      s.title.contains('中') || s.title.contains('繁') || s.title.contains('簡') ||
      s.title.toLowerCase().contains('cht') || s.title.toLowerCase().contains('chs');
    final textSubs = allSubs.where((s) => s.isTextBased).toList();
    return allSubs.where((s) => s.isDefault).firstOrNull ??
      textSubs.where(isZh).firstOrNull ??
      allSubs.where(isZh).firstOrNull;
  }
  Future<void> _initPlayback() async {
    final ctrl = context.read<AccountController>();
    final platform = _player.platform as dynamic;
    // mpv 屬性: 硬解優先、網路快取、快速 seek
    await platform.setProperty('hwdec', 'auto-safe');
    await platform.setProperty('cache', 'yes');
    await platform.setProperty('demuxer-max-bytes', '268435456');
    await platform.setProperty('demuxer-readahead-secs', '30');
    await platform.setProperty('network-timeout', '10');
    // mkv demuxer 要建 file cache 時用: 預設 cache 目錄在沙盒裡可能不可寫
    // (日誌: Failed to create file cache), 明確指到 App 支援目錄。
    try {
      final sup = await getApplicationSupportDirectory();
      await platform.setProperty('cache-dir', '${sup.path}/mpvcache');
    } catch (_) {}
    // 內嵌文字軌走 libass 渲染: 內建 libmpv 的 fontconfig 找不到中文字形,
    // 中文字幕全變方框 (日誌刷 fontselect failed to find any fallback)。
    // 把 App 內附的 Noto Sans CJK 子集字型 (GBK+Big5 全字集) 寫到支援目錄指給 mpv。
    try {
      final data = await rootBundle.load('assets/fonts/NotoSansCJK-Subset.otf');
      final dir = await getApplicationSupportDirectory();
      final fontFile = File('${dir.path}/fonts/NotoSansCJK-Subset.otf');
      if (!await fontFile.exists() || await fontFile.length() != data.lengthInBytes) {
        await fontFile.create(recursive: true);
        await fontFile.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      }
      await platform.setProperty('sub-fonts-dir', fontFile.parent.path);
      await platform.setProperty('sub-font', 'Noto Sans CJK SC');
    } catch (_) {}
    // 雙保險：media_kit 未開 libass 時會把 sub-visibility 預設成 no，
    // 開播前先顯式寫 yes（_forceMpvSub 裡寫的那次是選軌時才寫，開播前
    // 這次保證 mpv 從起播起就允許顯示字幕）。
    await platform.setProperty('sub-visibility', 'yes');
    final source = await PlaybackResolver(ctrl.active!).resolve(widget.item.id);
    if (mounted) setState(() {
      _embySubs = source.subtitleStreams; _mediaSourceId = source.mediaSourceId;
      _isDirectPlay = source.isDirectPlay;
      _embyInv = source.subtitleStreams.map((s) =>
        '#${s.index} ${s.language ?? '?'} ${s.codec ?? ''}${s.isExternal ? ' 外掛' : ' 內嵌'}${s.isDefault ? ' 預設' : ''}').join(' | ');
    });
    // 第五輪：自動挑中的是內嵌圖形字幕時，open 之前先把 sid 選項預置
    // 好，讓 mpv 初始選軌直接選上。真機第四輪：起播後 setSubtitleTrack
    // 寫 sid、300ms 讀回恆為 no（3 次全落在頭幾秒）；本地 mpv 0.37
    // 同構實測同樣的寫法立即生效——疑似初始載入/續播 seek 窗口會吞掉
    // 事後寫入，預置走的是另一條路（載入時就帶著選項做初始選軌）。
    // 預置值 = 該流在「內嵌字幕」子集中的位置 +1：mpv 字幕軌按類型
    // 編號 1..N、順序同容器流序（本地實測與真機 track-list 一致）。
    // 起播後原有的套用/驗證照舊跑，預置只是多一條路；文字軌不預置
    // （下載成功後它會自己關掉 mpv 字幕，預置反而多餘）。
    final prePick = _pickAutoSubtitle(source.subtitleStreams);
    if (prePick != null && !prePick.isExternal && !prePick.isTextBased) {
      final embeddedSubs =
        source.subtitleStreams.where((e) => !e.isExternal).toList();
      final pos = embeddedSubs.indexWhere((e) => e.index == prePick.index);
      if (pos >= 0) {
        try { await platform.setProperty('sid', '${pos + 1}'); } catch (_) {}
      }
    }
    // 直鏈拒絕 seek 的退路（兩層）: 有些片源（網盤直鏈常見）對 Range 請求
    // 回 403, MKV 讀不到尾部索引就一直黑屏（日誌: Seek failed + 403）。
    // 看門狗必須在 open 之前就架好: open() 要等 demuxer 載入完才返回,
    // 卡在索引 seek 時它遲遲不返回, 架在 open 之後的計時器根本跑不到。
    // 第 1 層（滿 10 秒）: stream-lavf-o seekable=0 叫 ffmpeg 不要再 seek,
    // 改順序讀取先出畫面（已下載區段靠 demuxer 快取 seek）。
    // 第 2 層（滿 35 秒）: 改走 Emby 伺服器自己的靜態串流網址（伺服器代讀
    // 原檔再供片, Range 由 Emby 處理）, 仍帶 seekable=0 防被轉址回直鏈。
    // 狀態寫 _fallbackStatus（診斷區獨立一行）不寫 _subDiag — _subDiag 會
    // 被 open 返回後的字幕狀態指派覆寫, 退路證據會消失（上一版的教訓）。
    _seek403Seen = false;
    _fallbackStage = 0;
    _fallbackStatus = '看門狗監控中（未觸發）';
    final openWatchStart = DateTime.now();
    _fallbackTimer?.cancel();
    _fallbackTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted) { _fallbackTimer?.cancel(); return; }
      final pos = _player.state.position;
      if (pos > Duration.zero) {
        // 記錄實際位置再停: 若位置其實有前進只是沒出畫面, 截圖能看出來
        final stageText = _fallbackStage > 0 ? '已觸發第 $_fallbackStage 層' : '未觸發';
        setState(() => _fallbackStatus = '看門狗停止: 位置已前進至 $pos（退路$stageText）');
        _fallbackTimer?.cancel();
        return;
      }
      // seek/403 證據雙保險: 旗標或日誌列表任一有就算（同源, 防其一失靈）
      final seekSeen = _seek403Seen || _mpvLogLines.any((l) =>
        l.contains('Seek failed') || l.contains('403 Forbidden'));
      if (!seekSeen) return;
      final elapsed = DateTime.now().difference(openWatchStart);
      if (_fallbackStage == 0 && _fallbackStatus == '看門狗監控中（未觸發）') {
        setState(() => _fallbackStatus = '看門狗監控中（已見 seek/403, ${elapsed.inSeconds}s）');
      }
      if (_fallbackStage == 0 && elapsed >= const Duration(seconds: 10)) {
        _fallbackStage = 1;
        try {
          await platform.setProperty('stream-lavf-o', 'seekable=0');
          await platform.setProperty('demuxer-seekable-cache', 'yes');
          // 順序讀取時頻寬就是片源直鏈的上限 (常只有數百 KB/s), 預設的
          // 邊播邊追很容易斷糧卡頓 (真機日誌: A/V desync)。退路模式改
          // 「先存糧再播」: 緩衝不足就暫停等, 攢夠 15 秒量才繼續, 並把
          // 預讀拉長到 60 秒 / 快取窗口 120 秒 — 用偶爾的轉圈換流暢。
          await platform.setProperty('cache-pause', 'yes');
          await platform.setProperty('cache-pause-initial', 'yes');
          await platform.setProperty('cache-pause-wait', '15');
          await platform.setProperty('demuxer-readahead-secs', '60');
          await platform.setProperty('cache-secs', '120');
        } catch (_) {}
        if (mounted) setState(() => _fallbackStatus =
          '第 1 層已觸發 (${elapsed.inSeconds}s): 關閉 seek, 串流模式重開');
        await _player.open(Media(source.url));
        return;
      }
      if (_fallbackStage == 1 && elapsed >= const Duration(seconds: 35)) {
        _fallbackStage = 2;
        _fallbackTimer?.cancel();
        final acc = ctrl.client?.account;
        if (acc != null && _mediaSourceId != null) {
          final proxied = '${acc.serverUrl}/Videos/${widget.item.id}/stream.mkv'
              '?Static=true&MediaSourceId=$_mediaSourceId&api_key=${acc.accessToken}';
          if (mounted) setState(() => _fallbackStatus =
            '$_fallbackStatus; 第 2 層已觸發 (${elapsed.inSeconds}s): 改走 Emby 伺服器串流重開');
          await _player.open(Media(proxied));
        } else if (mounted) {
          setState(() => _fallbackStatus =
            '$_fallbackStatus; 第 2 層無法執行: 缺少伺服器資訊');
        }
      }
    });
    await _player.open(Media(source.url,
      start: widget.item.resumePosition > Duration.zero ? widget.item.resumePosition : null));
    // 自動開字幕 (其他播放器看劇都有字幕的預期): 優先 Emby 標記的預設軌,
    // 其次第一條中文字幕; 只自動開文字型, 選不到就不強開
    final textSubs = source.subtitleStreams.where((s) => s.isTextBased).toList();
    if (mounted) setState(() => _subDiag = source.subtitleStreams.isEmpty
      ? '這一集 Emby 沒有回報任何字幕流'
      : '共 ${source.subtitleStreams.length} 條字幕流 (文字型 ${textSubs.length} 條), 自動選擇中…');
    // 進度回報先啟動：舊版 _initPlayback 在這裡 await 整條字幕鏈（文字軌要
    // 逐個試下載 URL、每候選 300ms 驗證、失敗再 500ms/1s 重試），reportStart
    // 與 10 秒進度定時器全被拖在後面，體感上就是「播放變慢、要卡一會」。
    // mpv 播放本身在 native 執行緒跑，不會被 Dart await 卡住，但進度回報
    // 與字幕橫幅的時序全被拖亂。
    final client = ctrl.client!;
    unawaited(client.reportStart(widget.item.id, '').catchError((_) {}));
    _progressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      client.reportProgress(widget.item.id, '', _player.state.position,
        isPaused: !_player.state.playing).catchError((_) {});
    });
    final allSubs = source.subtitleStreams;
    if (allSubs.isNotEmpty) {
      final pick = _pickAutoSubtitle(allSubs);
      if (pick != null && mounted) {
        // 字幕驗證改後台觸發，不 await：成功/失敗由 _selectEmbySubtitle 各
        // 完成路徑自己顯示橫幅；_initPlayback 不再拿中間態 _subDiag 當
        // 最終結果發「字幕未生效」橫幅（截圖 1 的下載失敗橫幅就是這樣來的：
        // 當時 _subDiag 還是下載失敗的中間值，而 mpv 退路還沒跑完）。
        unawaited(_selectEmbySubtitle(pick, silent: true));
      }
      else if (mounted) setState(() =>
        _subDiag = '有 ${allSubs.length} 條字幕但未標預設/中文, 請在字幕選單手動選 (選單會顯示載入結果)');
    }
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
    _fallbackTimer?.cancel();
    _rateTimer?.cancel();
    _hideTimer?.cancel();
    _bannerTimer?.cancel();
    _mpvRetryTimer?.cancel();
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
    final showUi = _controlsVisible && !_recording && !_locked;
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
        behavior: HitTestBehavior.opaque,
        onTap: _locked ? _pokeLockBtn : _toggleControls,
        child: Container(color: Colors.transparent))),
      // 鎖定中: 點畫面叫出的解鎖鈕 (放在頂欄鎖定鈕的同一位置, 避開靈動島)
      if (_locked && _lockBtnVisible && !_recording)
        Positioned(top: 0, left: 0, right: 0, child: Container(
          decoration: const BoxDecoration(gradient: LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.black87, Colors.transparent])),
          child: SafeArea(child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 18),
            child: Row(children: [
              const Spacer(),
              Material(color: Colors.black54, borderRadius: BorderRadius.circular(20),
                child: InkWell(borderRadius: BorderRadius.circular(20), onTap: _unlockScreen,
                  child: const Padding(padding: EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.lock, color: Colors.white, size: 18),
                      SizedBox(width: 6),
                      Text('解鎖', style: TextStyle(color: Colors.white, fontSize: 13)),
                    ])))),
              const SizedBox(width: 8),
              const SizedBox(width: 40), // 錄製鈕的槽位留空, 解鎖鈕才對齊鎖定鈕
            ]))))),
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
              _circleBtn(Icons.lock_open, '鎖定螢幕', _lockScreen, size: 19),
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
