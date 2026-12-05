import 'dart:convert';
import 'package:dio/dio.dart';
import 'emby_models.dart';
import 'subtitle_decoders.dart';

/// Emby API 客戶端 — 對應官方 Emby Server REST API。
/// 參考: https://dev.emby.media/reference/RestAPI.html
class EmbyClient {
  final EmbyAccount account;
  late final Dio _dio;
  static const clientName = 'Tobey Player';
  static const appVersion = '1.0.0';

  EmbyClient(this.account) {
    _dio = Dio(BaseOptions(baseUrl: account.serverUrl,
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 15)));
  }

  String get _authHeader =>
    'MediaBrowser Client="$clientName", Device="${_deviceName()}", DeviceId="${account.deviceId}", Version="$appVersion", Token="${account.accessToken}"';
  String _deviceName() => 'Phone';

  Options get _opts => Options(headers: {
    'X-Emby-Authorization': _authHeader,
    'X-Emby-Token': account.accessToken,
  });

  /// 登入 (新增帳號時用, 靜態方法, 此時尚無 Token)
  static Future<EmbyAccount> login({
    required String serverUrl, required String username, required String password,
    required String localId, required String deviceId,
  }) async {
    final dio = Dio(BaseOptions(baseUrl: serverUrl.replaceAll(RegExp(r'/+$'), '')));
    final auth = 'MediaBrowser Client="$clientName", Device="Phone", DeviceId="$deviceId", Version="$appVersion"';
    final res = await dio.post('/Users/AuthenticateByName',
      data: {'Username': username, 'Pw': password},
      options: Options(headers: {'X-Emby-Authorization': auth}));
    final info = await dio.get('/System/Info/Public');
    return EmbyAccount(
      id: localId, serverUrl: dio.options.baseUrl,
      serverName: info.data['ServerName'] ?? serverUrl,
      username: username, userId: res.data['User']['Id'],
      accessToken: res.data['AccessToken'], deviceId: deviceId);
  }

  String imageUrl(String itemId, {String type = 'Primary', int maxWidth = 600, String? tag}) {
    var u = '${account.serverUrl}/Items/$itemId/Images/$type?maxWidth=$maxWidth&quality=90&api_key=${account.accessToken}';
    if (tag != null) u += '&tag=$tag';
    return u;
  }

  /// 媒體庫列表 (電影庫 / 劇集庫 / 音樂庫...)
  Future<List<EmbyItem>> getViews() async {
    final r = await _dio.get('/Users/${account.userId}/Views', options: _opts);
    return (r.data['Items'] as List).map((e) => EmbyItem.fromJson(e)).toList();
  }

  /// 繼續觀看 (有播放進度的)
  Future<List<EmbyItem>> getResume({int limit = 20}) async {
    final r = await _dio.get('/Users/${account.userId}/Items/Resume',
      queryParameters: {'Limit': limit, 'Fields': 'Overview,Genres', 'MediaTypes': 'Video'}, options: _opts);
    return (r.data['Items'] as List).map((e) => EmbyItem.fromJson(e)).toList();
  }

  /// 最新加入
  Future<List<EmbyItem>> getLatest({int limit = 20}) async {
    final r = await _dio.get('/Users/${account.userId}/Items/Latest',
      queryParameters: {'Limit': limit, 'Fields': 'Overview,Genres'}, options: _opts);
    return (r.data as List).map((e) => EmbyItem.fromJson(e)).toList();
  }

  /// 某媒體庫 / 某劇集下的子項, 支援分頁
  Future<List<EmbyItem>> getItems({String? parentId, String? types, String? search,
      String sortBy = 'SortName', int startIndex = 0, int limit = 60}) async {
    final r = await _dio.get('/Users/${account.userId}/Items',
      queryParameters: {
        if (parentId != null) 'ParentId': parentId,
        if (types != null) 'IncludeItemTypes': types,
        if (search != null && search.isNotEmpty) 'SearchTerm': search,
        'Recursive': true, 'SortBy': sortBy, 'SortOrder': 'Ascending',
        'StartIndex': startIndex, 'Limit': limit, 'Fields': 'Overview,Genres',
      }, options: _opts);
    return (r.data['Items'] as List).map((e) => EmbyItem.fromJson(e)).toList();
  }

  Future<EmbyItem> getItem(String id) async {
    final r = await _dio.get('/Users/${account.userId}/Items/$id', options: _opts);
    return EmbyItem.fromJson(r.data);
  }

  /// 詳情頁用的完整資料: 演員、製作地、上映日、分級等
  Future<EmbyItem> getItemDetail(String id) async {
    final r = await _dio.get('/Users/${account.userId}/Items/$id',
      queryParameters: {'Fields': 'People,Overview,Genres,ProductionLocations,PremiereDate,OfficialRating'},
      options: _opts);
    return EmbyItem.fromJson(r.data);
  }

  /// 播放資源資訊 (畫質/大小/碼率/HDR), 詳情頁資源卡用; 失敗回 null 不擋頁面
  Future<MediaSourceInfo?> getMediaSourceInfo(String itemId) async {
    try {
      final r = await _dio.post('/Items/$itemId/PlaybackInfo',
        queryParameters: {'UserId': account.userId},
        data: {'UserId': account.userId}, options: _opts);
      final list = (r.data['MediaSources'] as List?) ?? [];
      if (list.isEmpty) return null;
      return MediaSourceInfo.fromJson(list.first as Map<String, dynamic>);
    } catch (_) { return null; }
  }

  /// 下載原始檔案 (位元組不動的原片), 存到 savePath; 支援進度回報與取消
  Future<void> downloadOriginal(String itemId, String savePath, {
    void Function(int received, int total)? onProgress, CancelToken? cancelToken,
  }) => _dio.download(
    '${account.serverUrl}/Items/$itemId/Download?api_key=${account.accessToken}',
    savePath, onReceiveProgress: onProgress, cancelToken: cancelToken, options: _opts);

  /// 字幕標題/語言的繁體線索: 繁/BIG5/cht → 傳統字幕多半是 Big5, 先驗它。
  bool _preferBig5(EmbySubtitleStream s) {
    final t = '${s.title} ${s.language ?? ''}';
    return t.contains('繁') || t.toUpperCase().contains('BIG5') ||
        (s.language ?? '').toLowerCase() == 'cht';
  }

  /// 字幕位元組解碼: 先認 BOM (UTF-8 / UTF-16LE / UTF-16BE), 再嚴格 UTF-8,
  /// 再 GBK/Big5 查表解碼 (原始外掛/內嵌字幕常見)。全部不可信才回 null 跳過。
  /// 以前用 allowMalformed 硬解 UTF-8: GBK/Big5 檔壞位元組全變 U+FFFD,
  /// 時間軸照樣解析過關, 上屏就是滿屏方框 (亂碼), 還擋住後面真正可用的候選。
  String? _decodeSubtitleBytes(List<int> bytes, {bool preferBig5 = false}) {
    if (bytes.length >= 2) {
      if (bytes[0] == 0xFF && bytes[1] == 0xFE) return _decodeUtf16(bytes.sublist(2), true);
      if (bytes[0] == 0xFE && bytes[1] == 0xFF) return _decodeUtf16(bytes.sublist(2), false);
    }
    try {
      var text = utf8.decode(bytes); // 嚴格模式: 壞位元組直接丟例外
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      return text;
    } catch (_) {
      return decodeLegacyChinese(bytes, preferBig5: preferBig5);
    }
  }

  String _decodeUtf16(List<int> bytes, bool littleEndian) {
    final units = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      units.add(littleEndian
        ? (bytes[i] | (bytes[i + 1] << 8))
        : ((bytes[i] << 8) | bytes[i + 1]));
    }
    return String.fromCharCodes(units);
  }

  /// 抓一條字幕流的文字內容 (內嵌/外掛都走 Emby 的 Subtitles 端點, 伺服器端抽取)。
  /// 優先用 PlaybackInfo 給的 DeliveryUrl; 沒有時按 codec 組 Stream.{fmt} 端點。
  /// 回傳純文字 (SRT/ASS/VTT 原格式), 丟例外表示抓取失敗, 由呼叫端走備援路徑。
  /// 字幕下載的多候選路徑 (v1.0.10): 依序嘗試所有合理網址, 把成功的都返回給播放頁逐個解析,
  /// 全部失敗時把每條路的錯誤併成一句話丟出 — 播放頁會顯示在診斷區, 不再靜默失敗。
  /// 候選: ①DeliveryUrl 改 .srt (Emby 伺服器端轉 UTF-8 SRT) ②自組端點 .srt
  ///      ③DeliveryUrl 原格式 ④自組端點原格式 (原格式由 codec 推導)
  Future<List<({String label, String text})>> fetchSubtitleCandidates({
    required String itemId, required String mediaSourceId,
    required EmbySubtitleStream stream,
  }) async {
    // 第二道防線: 圖形字幕 (PGS 等位圖) 無法轉 SRT, Emby 會回 200、0 位元組;
    // 即使呼叫端守衛被繞過, 這裡也不該憑空造 SRT 候選去請求
    if (!stream.isTextBased) {
      throw Exception('圖形字幕 (${stream.codec}) 無法轉 SRT');
    }
    const fmtMap = {'subrip': 'srt', 'srt': 'srt', 'ass': 'ass', 'ssa': 'ssa',
      'webvtt': 'vtt', 'vtt': 'vtt', 'mov_text': 'srt', 'text': 'srt', 'tx3g': 'srt'};
    // 不再預設回落 'srt': 未知格式 origFmt 為 null 時不生成第 4 候選
    final String? origFmt = fmtMap[(stream.codec ?? '').toLowerCase()];
    String built(String fmt) => '${account.serverUrl}/Videos/$itemId/$mediaSourceId'
      '/Subtitles/${stream.index}/Stream.$fmt?api_key=${account.accessToken}';
    final candidates = <({String label, String url})>[];
    final errors = <String>[]; // 只記真正的請求失敗（空內容 / HTTP 錯誤）
    final skipped = <String>[]; // 去重跳過的候選：只是同一 URL，不算失敗，
    // 不放進最終拋出的錯誤，否則橫幅會被「已跳過」洗版、看不到真正原因
    final seen = <String, String>{};
    void add(String label, String url) {
      final existing = seen[url];
      if (existing == null) {
        seen[url] = label;
        candidates.add((label: label, url: url));
      } else {
        skipped.add('$label: 與「$existing」URL 相同，已跳過');
      }
    }
    if (stream.deliveryUrl != null) {
      add('伺服器網址轉SRT', stream.deliveryUrl!.replaceAll(RegExp(r'Stream\.[A-Za-z0-9]+'), 'Stream.srt'));
    }
    add('標準端點SRT', built('srt'));
    if (stream.deliveryUrl != null) add('伺服器網址原格式', stream.deliveryUrl!);
    if (origFmt != null) add('標準端點原格式', built(origFmt));
    final ok = <({String label, String text})>[];
    for (final c in candidates) {
      try {
        final r = await _dio.get<List<int>>(c.url,
          options: _opts.copyWith(responseType: ResponseType.bytes,
            receiveTimeout: const Duration(seconds: 45)));
        final bytes = r.data ?? const <int>[];
        if (bytes.isEmpty) { errors.add('${c.label}: 空內容(HTTP ${r.statusCode})'); continue; }
        final text = _decodeSubtitleBytes(bytes, preferBig5: _preferBig5(stream));
        if (text == null) { errors.add('${c.label}: 編碼無法辨識, 已跳過'); continue; }
        ok.add((label: '${c.label} ${bytes.length}B', text: text));
      } catch (e) {
        errors.add('${c.label}: ${e.toString().split('\n').first}');
      }
    }
    if (ok.isEmpty) throw Exception(errors.isEmpty
      ? '無可用候選 URL（${skipped.join('；')}）'
      : errors.join(' | '));
    return ok;
  }

  /// 收藏 / 取消收藏
  Future<void> setFavorite(String itemId, bool favorite) async {
    if (favorite) {
      await _dio.post('/Users/${account.userId}/FavoriteItems/$itemId', options: _opts);
    } else {
      await _dio.delete('/Users/${account.userId}/FavoriteItems/$itemId', options: _opts);
    }
  }

  /// 標記已看 / 未看
  Future<void> setPlayed(String itemId, bool played) async {
    if (played) {
      await _dio.post('/Users/${account.userId}/PlayedItems/$itemId', options: _opts);
    } else {
      await _dio.delete('/Users/${account.userId}/PlayedItems/$itemId', options: _opts);
    }
  }
  Future<List<EmbyItem>> getSeasons(String seriesId) =>
      getItems(parentId: seriesId, types: 'Season', sortBy: 'IndexNumber');
  Future<List<EmbyItem>> getEpisodes(String seriesId, String seasonId) async {
    final r = await _dio.get('/Shows/$seriesId/Episodes',
      queryParameters: {'UserId': account.userId, 'SeasonId': seasonId, 'Fields': 'Overview'}, options: _opts);
    return (r.data['Items'] as List).map((e) => EmbyItem.fromJson(e)).toList();
  }
  Future<List<EmbyItem>> getCast(String id) async {
    final item = await getItem(id);
    return [item]; // 人員明細在 People 欄位, 詳見 detail_page 的解析
  }

  // ---- 播放進度回報 (讓其他裝置能接續觀看) ----
  Future<void> reportStart(String itemId, String playSessionId) => _dio.post('/Sessions/Playing',
    data: {'ItemId': itemId, 'PlaySessionId': playSessionId, 'CanSeek': true}, options: _opts);
  Future<void> reportProgress(String itemId, String playSessionId, Duration pos, {bool isPaused = false}) =>
    _dio.post('/Sessions/Playing/Progress',
      data: {'ItemId': itemId, 'PlaySessionId': playSessionId,
        'PositionTicks': pos.inMicroseconds * 10, 'IsPaused': isPaused}, options: _opts);
  Future<void> reportStopped(String itemId, String playSessionId, Duration pos) =>
    _dio.post('/Sessions/Playing/Stopped',
      data: {'ItemId': itemId, 'PlaySessionId': playSessionId,
        'PositionTicks': pos.inMicroseconds * 10}, options: _opts);
}
