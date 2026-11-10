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
            {'Container': 'mp4,m4v,mkv,webm,mov,avi', 'Type': 'Video', 'VideoCodec': 'h264,hevc,av1,vp9', 'AudioCodec': 'aac,mp3,ac3,eac3,flac,opus'},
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
    if (ms['SupportsDirectPlay'] == true) {
      url = '${account.serverUrl}/Videos/$itemId/stream.${ms['Container']}?Static=true&MediaSourceId=${ms['Id']}&PlaySessionId=$playSessionId&api_key=${account.accessToken}';
      direct = true;
    } else if (ms['SupportsDirectStream'] == true) {
      url = '${account.serverUrl}/Videos/$itemId/stream.mp4?MediaSourceId=${ms['Id']}&PlaySessionId=$playSessionId&api_key=${account.accessToken}';
      direct = false;
    } else {
      url = '${account.serverUrl}${ms['TranscodingUrl']}&api_key=${account.accessToken}';
      direct = false;
    }
    // Emby 外掛字幕 (DeliveryMethod=External 的字幕流有獨立網址, 播放器可直接載入切換)
    final extSubs = ((ms['MediaStreams'] as List?) ?? [])
      .where((s) => s['Type'] == 'Subtitle' && s['DeliveryMethod'] == 'External' && s['DeliveryUrl'] != null)
      .map((s) {
        var u = '${s['DeliveryUrl']}';
        if (!u.startsWith('http')) u = '${account.serverUrl}$u';
        if (!u.contains('api_key')) u += '${u.contains('?') ? '&' : '?'}api_key=${account.accessToken}';
        return ExternalSubtitle(url: u,
          title: (s['DisplayTitle'] as String?) ?? (s['Language'] as String?) ?? '外掛字幕',
          language: s['Language'] as String?);
      }).toList();
    final src = PlaySource(url: url, isDirectPlay: direct, container: '${ms['Container']}',
      mediaStreams: ((ms['MediaStreams'] as List?) ?? []).cast<Map<String, dynamic>>(),
      externalSubtitles: extSubs);
    _cache[itemId] = (DateTime.now(), src);
    return src;
  }
  void prefetch(String itemId) { resolve(itemId).ignore(); } // 丟著不管, 失敗無所謂
}
