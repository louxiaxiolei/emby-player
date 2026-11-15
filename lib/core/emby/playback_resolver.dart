import 'package:dio/dio.dart';
import 'emby_models.dart';

/// 快速起播核心:
/// 1) 優先 DirectPlay 直連原檔, 其次 DirectStream (只換容器不轉碼), 最後才轉碼
/// 2) PlaybackInfo 預取 — 使用者在詳情頁停留 / 手指觸碰海報時就先請求,
///    真正按下播放時直接命中快取, 省掉一整個 RTT (實測可省 300-1200ms)
/// 3) 快取 30 秒, 過期自動失效
class PlaybackResolver {
  final EmbyAccount account;
  final _dio = Dio();
  final _cache = <String, (DateTime, PlaySource)>{};
  PlaybackResolver(this.account);

  String get _auth =>
    'MediaBrowser Client="Tobey Player", Device="Phone", DeviceId="${account.deviceId}", Version="1.0.0", Token="${account.accessToken}"';

  Future<PlaySource> resolve(String itemId, {Duration? startAt}) async {
    final hit = _cache[itemId];
    if (hit != null && DateTime.now().difference(hit.$1) < const Duration(seconds: 30)) return hit.$2;
    final res = await _dio.post('${account.serverUrl}/Items/$itemId/PlaybackInfo',
      queryParameters: {'UserId': account.userId},
      data: {
        'DeviceProfile': {
          'MaxStreamingBitrate': 140000000,
          'DirectPlayProfiles': [
            // 不限制音視頻編碼: mpv 全都能解, 避免 DTS/TrueHD 等被迫轉碼而丟掉 PGS 字幕
            {'Container': 'mp4,m4v,mkv,webm,mov,avi,ts,m2ts,wmv,flv', 'Type': 'Video'},
          ],
          'TranscodingProfiles': [
            {'Container': 'ts', 'Type': 'Video', 'Protocol': 'hls', 'VideoCodec': 'h264', 'AudioCodec': 'aac', 'Context': 'Streaming', 'MaxAudioChannels': '6'},
          ],
          'SubtitleProfiles': [
            {'Format': 'srt,ass,ssa,vtt', 'Method': 'External'},
            {'Format': 'srt,ass,ssa,vtt,pgssub,dvdsub', 'Method': 'Embed'},
          ],
        },
      },
      options: Options(headers: {'X-Emby-Authorization': _auth, 'X-Emby-Token': account.accessToken}));
    final ms = (res.data['MediaSources'] as List).first as Map<String, dynamic>;
    final playSessionId = res.data['PlaySessionId'];
    final String url; final bool direct;
    final hasSubs = ((ms['MediaStreams'] as List?) ?? [])
      .any((s) => s is Map && s['Type'] == 'Subtitle');
    // 有字幕時優先原檔直連: DirectStream(mp4) 與 HLS 轉碼都會丟掉 PGS 圖形字幕
    if (ms['SupportsDirectPlay'] == true ||
        (hasSubs && ms['Path'] != null && ms['Container'] != null)) {
      url = '${account.serverUrl}/Videos/$itemId/stream.${ms['Container']}?Static=true&MediaSourceId=${ms['Id']}&PlaySessionId=$playSessionId&api_key=${account.accessToken}';
      direct = true;
    } else if (ms['SupportsDirectStream'] == true) {
      url = '${account.serverUrl}/Videos/$itemId/stream.mp4?MediaSourceId=${ms['Id']}&PlaySessionId=$playSessionId&api_key=${account.accessToken}';
      direct = false;
    } else {
      url = '${account.serverUrl}${ms['TranscodingUrl']}&api_key=${account.accessToken}';
      direct = false;
    }
    // 字幕流: 內嵌與外掛全部收進來統一處理 (播放頁選字幕時走 Emby 端點下載內容,
    // 不再把網址丟給 mpv 自己抓 — v1.0.6 實測選了不顯示)
    String? absUrl(dynamic raw) {
      if (raw == null) return null;
      var u = '$raw';
      if (!u.startsWith('http')) u = '${account.serverUrl}$u';
      if (!u.contains('api_key')) u += '${u.contains('?') ? '&' : '?'}api_key=${account.accessToken}';
      return u;
    }
    final allStreams = ((ms['MediaStreams'] as List?) ?? []).cast<Map<String, dynamic>>();
    final subStreams = allStreams
      .where((s) => s['Type'] == 'Subtitle')
      .map((s) => EmbySubtitleStream(
        index: (s['Index'] as num?)?.toInt() ?? -1,
        title: (s['DisplayTitle'] as String?) ?? (s['Language'] as String?) ?? '字幕',
        language: s['Language'] as String?,
        codec: s['Codec'] as String?,
        isExternal: s['IsExternal'] == true || s['DeliveryMethod'] == 'External',
        isDefault: s['IsDefault'] == true,
        deliveryUrl: absUrl(s['DeliveryUrl'])))
      .toList();
    final extSubs = subStreams
      .where((s) => s.isExternal && s.deliveryUrl != null)
      .map((s) => ExternalSubtitle(url: s.deliveryUrl!, title: s.title, language: s.language))
      .toList();
    final src = PlaySource(url: url, isDirectPlay: direct, container: '${ms['Container']}',
      mediaSourceId: '${ms['Id']}',
      mediaStreams: allStreams,
      externalSubtitles: extSubs, subtitleStreams: subStreams);
    _cache[itemId] = (DateTime.now(), src);
    return src;
  }
  void prefetch(String itemId) { resolve(itemId).ignore(); } // 丟著不管, 失敗無所謂
}
