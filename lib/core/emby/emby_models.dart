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

class EmbyItem {
  final String id;
  final String name;
  final String type; // Movie, Series, Episode, BoxSet, MusicAlbum...
  final String? overview;
  final int? productionYear;
  final double? communityRating;
  final int? runTimeTicks; // 1 tick = 100ns
  final String? seriesName;
  final int? indexNumber; // 集數
  final int? parentIndexNumber; // 季數
  final Map<String, String> primaryImageTags;
  final List<String> genres;
  final int? playbackPositionTicks;
  final bool played;
  final String? collectionType; // movies, tvshows...
  const EmbyItem({required this.id, required this.name, required this.type,
    this.overview, this.productionYear, this.communityRating, this.runTimeTicks,
    this.seriesName, this.indexNumber, this.parentIndexNumber,
    this.primaryImageTags = const {}, this.genres = const [],
    this.playbackPositionTicks, this.played = false, this.collectionType});
  Duration? get runtime => runTimeTicks == null ? null : Duration(microseconds: runTimeTicks! ~/ 10);
  Duration get resumePosition => Duration(microseconds: (playbackPositionTicks ?? 0) ~/ 10);
  double get playedPercentage => (runTimeTicks == null || runTimeTicks == 0 || playbackPositionTicks == null)
      ? 0 : (playbackPositionTicks! / runTimeTicks!).clamp(0, 1);
  factory EmbyItem.fromJson(Map<String, dynamic> j) => EmbyItem(
    id: j['Id'], name: j['Name'] ?? '',
    type: j['Type'] ?? '', overview: j['Overview'],
    productionYear: j['ProductionYear'],
    communityRating: (j['CommunityRating'] as num?)?.toDouble(),
    runTimeTicks: j['RunTimeTicks'],
    seriesName: j['SeriesName'], indexNumber: j['IndexNumber'],
    parentIndexNumber: j['ParentIndexNumber'],
    primaryImageTags: ((j['ImageTags'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v')),
    genres: ((j['Genres'] as List?) ?? []).map((e) => '$e').toList(),
    playbackPositionTicks: j['UserData']?['PlaybackPositionTicks'],
    played: j['UserData']?['Played'] ?? false,
    collectionType: j['CollectionType']);
}

class PlaySource {
  final String url; final bool isDirectPlay; final String container;
  final List<Map<String, dynamic>> mediaStreams;
  const PlaySource({required this.url, required this.isDirectPlay, required this.container, required this.mediaStreams});
}
