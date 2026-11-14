class EmbyAccount {
  final String id; // uuid, 本地唯一
  final String serverUrl; // e.g. https://emby.example.com:8096
  final String serverName;
  final String username;
  final String userId;
  final String accessToken;
  final String deviceId; // 每帳號固定一個, 方便 Emby 後台辨識裝置
  const EmbyAccount({required this.id, required this.serverUrl, required this.serverName,
    required this.username, required this.userId, required this.accessToken, required this.deviceId});
  Map<String, dynamic> toJson() => {'id': id, 'serverUrl': serverUrl, 'serverName': serverName,
    'username': username, 'userId': userId, 'accessToken': accessToken, 'deviceId': deviceId};
  factory EmbyAccount.fromJson(Map<String, dynamic> j) => EmbyAccount(
    id: j['id'], serverUrl: j['serverUrl'], serverName: j['serverName'] ?? '',
    username: j['username'], userId: j['userId'], accessToken: j['accessToken'], deviceId: j['deviceId']);
  String get avatarUrl => '$serverUrl/Users/$userId/Images/Primary?api_key=$accessToken';
}

class EmbyPerson {
  final String id;
  final String name;
  final String? role; // 飾演的角色名 (演員) 或職稱
  final String type; // Actor, Director, Writer...
  final String? imageTag;
  const EmbyPerson({required this.id, required this.name, this.role,
    required this.type, this.imageTag});
  factory EmbyPerson.fromJson(Map<String, dynamic> j) => EmbyPerson(
    id: j['Id'] ?? '', name: j['Name'] ?? '', role: j['Role'],
    type: j['Type'] ?? 'Actor', imageTag: j['PrimaryImageTag']);
}

class MediaSourceInfo {
  final String name;
  final String container;
  final int? sizeBytes;
  final int? bitrate;
  final int? videoWidth;
  final int? videoHeight;
  final String videoRange; // SDR / HDR10 / Dolby Vision...
  final String? videoCodec;
  final double? frameRate;
  final String audioText;     // 例: AAC · 5.1聲道 · 英語 (取預設音軌)
  final String subtitleText;  // 例: 繁體中文、簡體中文、英文 · 共3條 (沒有則空字串)
  final List<MediaStreamDetail> streams; // 全部流明細 (媒體資訊卡片組)
  const MediaSourceInfo({required this.name, required this.container, this.sizeBytes,
    this.bitrate, this.videoWidth, this.videoHeight, this.videoRange = 'SDR',
    this.videoCodec, this.frameRate, this.audioText = '', this.subtitleText = '',
    this.streams = const []});
  String get resolutionText =>
      (videoWidth != null && videoHeight != null) ? '$videoWidth × $videoHeight' : '';
  String get frameRateText =>
      frameRate == null ? '' : '${frameRate!.toStringAsFixed(frameRate! % 1 == 0 ? 0 : 2)} fps';
  String get qualityLabel {
    final h = videoHeight ?? 0, w = videoWidth ?? 0;
    if (h >= 2000 || w >= 3800) return '4K';
    if (h >= 1000 || w >= 1900) return '1080p';
    if (h >= 700 || w >= 1200) return '720p';
    return 'SD';
  }
  String get sizeText {
    if (sizeBytes == null) return '';
    final gb = sizeBytes! / 1000000000;
    if (gb >= 1) return '${gb.toStringAsFixed(2)} GB';
    return '${(sizeBytes! / 1000000).toStringAsFixed(0)} MB';
  }
  String get bitrateText =>
      bitrate == null ? '' : '${(bitrate! / 1000000).toStringAsFixed(2)} Mbps';
  factory MediaSourceInfo.fromJson(Map<String, dynamic> j) {
    final streams = ((j['MediaStreams'] as List?) ?? []).cast<Map<String, dynamic>>();
    final video = streams.where((s) => s['Type'] == 'Video').firstOrNull;
    final audios = streams.where((s) => s['Type'] == 'Audio').toList();
    final audio = audios.where((s) => s['IsDefault'] == true).firstOrNull ??
        (audios.isNotEmpty ? audios.first : null);
    var audioText = '';
    if (audio != null) {
      final ch = (audio['Channels'] as num?)?.toInt();
      final chText = ch == null ? '' : (ch >= 6 ? '5.1聲道' : ch == 2 ? '立體聲' : ch == 1 ? '單聲道' : '$ch聲道');
      audioText = [(audio['Codec'] as String?)?.toUpperCase(), chText, audio['Language'] as String?]
        .where((e) => e != null && e.isNotEmpty).join(' · ');
    }
    final subs = streams.where((s) => s['Type'] == 'Subtitle').toList();
    var subtitleText = '';
    if (subs.isNotEmpty) {
      final langs = subs.map((s) => (s['Language'] as String?) ?? '')
        .where((e) => e.isNotEmpty).toSet().take(3).join('、');
      subtitleText = '${langs.isEmpty ? '' : '$langs · '}共${subs.length}條';
    }
    return MediaSourceInfo(
      name: j['Name'] ?? '', container: '${j['Container'] ?? ''}',
      sizeBytes: j['Size'], bitrate: j['Bitrate'],
      videoWidth: video?['Width'], videoHeight: video?['Height'],
      videoRange: (video?['VideoRange'] as String?) ?? 'SDR',
      videoCodec: (video?['Codec'] as String?)?.toUpperCase(),
      frameRate: ((video?['RealFrameRate'] ?? video?['AverageFrameRate']) as num?)?.toDouble(),
      audioText: audioText, subtitleText: subtitleText,
      streams: streams.map(MediaStreamDetail.fromJson).toList());
  }
}

class EmbyItem {
  final String id;
  final String name;
  final String type; // Movie, Series, Episode, BoxSet, MusicAlbum...
  final String? overview;
  final int? productionYear;
  final double? communityRating;
  final double? criticRating;
  final String? officialRating; // PG-13, R, TV-MA...
  final DateTime? premiereDate;
  final List<String> productionLocations;
  final List<EmbyPerson> people;
  final bool isFavorite;
  final int? runTimeTicks; // 1 tick = 100ns
  final String? seriesName;
  final int? indexNumber; // 集數
  final int? parentIndexNumber; // 季數
  final Map<String, String> primaryImageTags;
  final List<String> genres;
  final int? playbackPositionTicks;
  final bool played;
  final String? collectionType; // movies, tvshows...
  final DateTime? dateCreated; // 加入媒體庫的時間 (媒體資訊區顯示)
  const EmbyItem({required this.id, required this.name, required this.type,
    this.overview, this.productionYear, this.communityRating, this.criticRating,
    this.officialRating, this.premiereDate, this.productionLocations = const [],
    this.people = const [], this.isFavorite = false,
    this.runTimeTicks,
    this.seriesName, this.indexNumber, this.parentIndexNumber,
    this.primaryImageTags = const {}, this.genres = const [],
    this.playbackPositionTicks, this.played = false, this.collectionType, this.dateCreated});
  bool get hasLogo => primaryImageTags.containsKey('Logo');
  Duration? get runtime => runTimeTicks == null ? null : Duration(microseconds: runTimeTicks! ~/ 10);
  Duration get resumePosition => Duration(microseconds: (playbackPositionTicks ?? 0) ~/ 10);
  double get playedPercentage => (runTimeTicks == null || runTimeTicks == 0 || playbackPositionTicks == null)
      ? 0 : (playbackPositionTicks! / runTimeTicks!).clamp(0, 1);
  factory EmbyItem.fromJson(Map<String, dynamic> j) => EmbyItem(
    id: j['Id'], name: j['Name'] ?? '',
    type: j['Type'] ?? '', overview: j['Overview'],
    productionYear: j['ProductionYear'],
    communityRating: (j['CommunityRating'] as num?)?.toDouble(),
    criticRating: (j['CriticRating'] as num?)?.toDouble(),
    officialRating: j['OfficialRating'],
    premiereDate: j['PremiereDate'] == null ? null : DateTime.tryParse('${j['PremiereDate']}'),
    productionLocations: ((j['ProductionLocations'] as List?) ?? []).map((e) => '$e').toList(),
    people: ((j['People'] as List?) ?? []).map((e) => EmbyPerson.fromJson(e as Map<String, dynamic>)).toList(),
    isFavorite: j['UserData']?['IsFavorite'] ?? false,
    runTimeTicks: j['RunTimeTicks'],
    seriesName: j['SeriesName'], indexNumber: j['IndexNumber'],
    parentIndexNumber: j['ParentIndexNumber'],
    primaryImageTags: ((j['ImageTags'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v')),
    genres: ((j['Genres'] as List?) ?? []).map((e) => '$e').toList(),
    playbackPositionTicks: j['UserData']?['PlaybackPositionTicks'],
    played: j['UserData']?['Played'] ?? false,
    collectionType: j['CollectionType'],
    dateCreated: j['DateCreated'] == null ? null : DateTime.tryParse('${j['DateCreated']}'));
}

/// 媒體源裡的單條流明細 (媒體資訊卡片組用: 影片/音頻/字幕各一張卡)
class MediaStreamDetail {
  final String type; // Video / Audio / Subtitle
  final String? title;
  final String? displayTitle;
  final String? codec;
  final String? language;
  final int? channels;
  final String? channelLayout;
  final int? sampleRate;
  final int? bitRate;
  final int? width;
  final int? height;
  final String videoRange;
  final String? profile;
  final String? colorSpace;
  final String? colorPrimaries;
  final int? bitDepth;
  final double? frameRate;
  final bool isDefault;
  final bool isExternal;
  const MediaStreamDetail({required this.type, this.title, this.displayTitle, this.codec,
    this.language, this.channels, this.channelLayout, this.sampleRate, this.bitRate,
    this.width, this.height, this.videoRange = 'SDR', this.profile, this.colorSpace,
    this.colorPrimaries, this.bitDepth, this.frameRate,
    this.isDefault = false, this.isExternal = false});
  String get bitRateText =>
    bitRate == null ? '' : '${(bitRate! / 1000000).toStringAsFixed(2)}Mbps';
  factory MediaStreamDetail.fromJson(Map<String, dynamic> j) => MediaStreamDetail(
    type: '${j['Type'] ?? ''}',
    title: j['Title'] as String?, displayTitle: j['DisplayTitle'] as String?,
    codec: (j['Codec'] as String?)?.toUpperCase(), language: j['Language'] as String?,
    channels: (j['Channels'] as num?)?.toInt(), channelLayout: j['ChannelLayout'] as String?,
    sampleRate: (j['SampleRate'] as num?)?.toInt(), bitRate: (j['BitRate'] as num?)?.toInt(),
    width: (j['Width'] as num?)?.toInt(), height: (j['Height'] as num?)?.toInt(),
    videoRange: (j['VideoRange'] as String?) ?? 'SDR', profile: j['Profile'] as String?,
    colorSpace: j['ColorSpace'] as String?, colorPrimaries: j['ColorPrimaries'] as String?,
    bitDepth: (j['BitDepth'] as num?)?.toInt(),
    frameRate: ((j['RealFrameRate'] ?? j['AverageFrameRate']) as num?)?.toDouble(),
    isDefault: j['IsDefault'] == true, isExternal: j['IsExternal'] == true);
}

class ExternalSubtitle {
  final String url; final String title; final String? language;
  const ExternalSubtitle({required this.url, required this.title, this.language});
}

/// Emby 媒體源裡的一條字幕流 (內嵌與外掛統一處理)。
/// 文字型字幕一律走 Emby 的 Subtitles 端點下載內容再餵給播放器,
/// 不再把網址丟給 mpv 自己抓 (抓取失敗會靜默無字幕, v1.0.6 的教訓)。
class EmbySubtitleStream {
  final int index;               // Emby MediaStream.Index (容器流序號)
  final String title;            // DisplayTitle
  final String? language;
  final String? codec;
  final bool isExternal;
  final bool isDefault;
  final String? deliveryUrl;     // 已補成絕對網址 (含 api_key), 可能為 null
  const EmbySubtitleStream({required this.index, required this.title, this.language,
    this.codec, required this.isExternal, required this.isDefault, this.deliveryUrl});
  /// PGS / VobSub 等圖形字幕沒辦法走文字下載路徑, 只能交回 mpv 內嵌軌選取.
  /// 白名單: 只有明確的文字格式才算文字; 未知 codec (含 null / 空 / 'pgs' 等)
  /// 一律判非文字, 寧可走 mpv 也不誤試 SRT 下載 (舊黑名單預設「未知即文字」是反的).
  bool get isTextBased {
    const text = {'subrip', 'srt', 'ass', 'ssa', 'vtt', 'webvtt', 'mov_text', 'tx3g', 'text'};
    return text.contains((codec ?? '').toLowerCase());
  }
}

class PlaySource {
  final String url; final bool isDirectPlay; final String container;
  final String mediaSourceId;
  final List<Map<String, dynamic>> mediaStreams;
  final List<ExternalSubtitle> externalSubtitles;
  final List<EmbySubtitleStream> subtitleStreams;
  const PlaySource({required this.url, required this.isDirectPlay, required this.container,
    required this.mediaSourceId, required this.mediaStreams,
    this.externalSubtitles = const [], this.subtitleStreams = const []});
}
