/// MoviePilot-V2 連結設定 (存在安全區, 密碼不落明文檔案)
class MpConfig {
  final String baseUrl; // 例: http://192.168.1.10:3000
  final String username;
  final String password;
  const MpConfig({required this.baseUrl, required this.username, required this.password});
  Map<String, dynamic> toJson() => {'baseUrl': baseUrl, 'username': username, 'password': password};
  factory MpConfig.fromJson(Map<String, dynamic> j) => MpConfig(
    baseUrl: j['baseUrl'], username: j['username'], password: j['password']);
}

/// TMDB 類型代碼對照 (MP 的 MediaInfo 只給 genre_ids)
const mpGenreNames = <int, String>{
  28: '動作', 12: '冒險', 16: '動畫', 35: '喜劇', 80: '犯罪', 99: '紀錄',
  18: '劇情', 10751: '家庭', 14: '奇幻', 36: '歷史', 27: '恐怖', 10402: '音樂',
  9648: '懸疑', 10749: '愛情', 878: '科幻', 10770: '電視電影', 53: '驚悚',
  10752: '戰爭', 37: '西部', 10759: '動作冒險', 10762: '兒童', 10763: '新聞',
  10764: '真人秀', 10765: '科幻奇幻', 10766: '肥皂劇', 10767: '脫口秀', 10768: '戰爭政治',
};

/// 發現頁的一條媒體 (來自 MP 的 recommend/discover, 本質是 TMDB 資料)
class MpMedia {
  final int tmdbId;
  final String? doubanId;
  final String title;
  final String? year;
  final bool isTv;
  final String? posterUrl;
  final String? backdropUrl;
  final double? voteAverage;
  final String overview;
  final String genresText;
  const MpMedia({required this.tmdbId, this.doubanId, required this.title, this.year, required this.isTv,
    this.posterUrl, this.backdropUrl, this.voteAverage, this.overview = '', this.genresText = ''});
  String get typeLabel => isTv ? '電視劇' : '電影';
  /// 豆瓣圖床 (doubanio) 有防盜鏈: 沒帶 Referer 直接 403 — 載圖時要附這些頭
  Map<String, String>? headersFor(String? url) =>
    (url != null && url.contains('doubanio'))
      ? const {'Referer': 'https://movie.douban.com/',
          'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15'}
      : null;
  Map<String, String>? get posterHeaders => headersFor(posterUrl);
  Map<String, String>? get backdropHeaders => headersFor(backdropUrl);
  bool get isDouban => tmdbId == 0 && doubanId != null;
  /// MP 的媒體身份字串: tmdb:123 / douban:456 (API 路徑與訂閱比對都用它)
  String get mediaKey => isDouban ? 'douban:$doubanId' : 'tmdb:$tmdbId';
  bool get hasId => tmdbId > 0 || (doubanId != null && doubanId!.isNotEmpty);
  factory MpMedia.fromJson(Map<String, dynamic> j) {
    final t = '${j['type'] ?? ''}';
    final isTv = t.contains('電視') || t.contains('电视') || t.toUpperCase().contains('TV');
    final genres = ((j['genre_ids'] as List?) ?? [])
      .map((e) => mpGenreNames[(e as num).toInt()]).where((e) => e != null).join(' / ');
    var dbId = (j['douban_id'] ?? j['doubanid'])?.toString();
    if (dbId == null || dbId.isEmpty || dbId == '0' || dbId == 'null') dbId = null;
    // 海報欄位各來源不一: TMDB 用 poster_path; 豆瓣原始資料可能是 cover_url / pic{large}
    String? poster = (j['poster_path'] as String?)?.isNotEmpty == true ? j['poster_path'] : null;
    poster ??= (j['cover_url'] as String?)?.isNotEmpty == true ? j['cover_url'] : null;
    final pic = j['pic'];
    if (poster == null && pic is Map) {
      poster = (pic['large'] ?? pic['normal'] ?? pic['small']) as String?;
    }
    poster ??= (j['cover'] as String?)?.isNotEmpty == true ? j['cover'] : null;
    final backdrop = (j['backdrop_path'] as String?)?.isNotEmpty == true ? j['backdrop_path'] : null;
    return MpMedia(
      tmdbId: ((j['tmdb_id'] ?? j['tmdbid']) as num?)?.toInt() ?? 0,
      doubanId: dbId,
      title: (j['title'] as String?) ?? (j['name'] as String?) ?? '',
      year: j['year']?.toString(),
      isTv: isTv,
      posterUrl: poster,
      backdropUrl: backdrop ?? poster,
      voteAverage: (j['vote_average'] as num?)?.toDouble(),
      overview: (j['overview'] as String?) ?? '',
      genresText: genres);
  }
}

/// 演員 (MP 的 tmdb credits)
class MpPerson {
  final String name;
  final String character;
  final String? imageUrl;
  const MpPerson({required this.name, this.character = '', this.imageUrl});
  factory MpPerson.fromJson(Map<String, dynamic> j) {
    String? img = (j['profile_path'] as String?) ?? (j['avatar'] as String?);
    final avatars = j['avatars']; // 豆瓣名人格式: avatars{large, medium, small}
    if ((img == null || img.isEmpty) && avatars is Map) {
      img = (avatars['large'] ?? avatars['medium'] ?? avatars['small']) as String?;
    }
    if (img != null && img.startsWith('/')) img = 'https://image.tmdb.org/t/p/w185$img';
    if (img != null && img.isEmpty) img = null;
    var character = (j['character'] as String?) ?? (j['role'] as String?) ?? '';
    if (character.isEmpty && j['roles'] is List && (j['roles'] as List).isNotEmpty) {
      character = '${(j['roles'] as List).first}';
    }
    return MpPerson(
      name: (j['name'] as String?) ?? '',
      character: character,
      imageUrl: img);
  }
}

/// MP 裡的一條訂閱
class MpSubscription {
  final int id;
  final int tmdbId;
  final String? doubanId;
  final String name;
  final bool isTv;
  final int? season;
  final String state; // R 進行中 / S 暫停 / C 已完成 (MP 的狀態碼)
  const MpSubscription({required this.id, required this.tmdbId, this.doubanId, required this.name,
    required this.isTv, this.season, this.state = ''});
  bool matches(MpMedia m) => m.isDouban
    ? (doubanId != null && doubanId == m.doubanId)
    : (tmdbId > 0 && tmdbId == m.tmdbId);
  factory MpSubscription.fromJson(Map<String, dynamic> j) {
    final t = '${j['type'] ?? ''}';
    var dbId = (j['doubanid'] ?? j['douban_id'])?.toString();
    if (dbId == null || dbId.isEmpty || dbId == '0' || dbId == 'null') dbId = null;
    return MpSubscription(
      id: ((j['id']) as num?)?.toInt() ?? 0,
      tmdbId: ((j['tmdbid'] ?? j['tmdb_id']) as num?)?.toInt() ?? 0,
      doubanId: dbId,
      name: (j['name'] as String?) ?? '',
      isTv: t.contains('電視') || t.contains('电视') || t.toUpperCase().contains('TV'),
      season: (j['season'] as num?)?.toInt(),
      state: '${j['state'] ?? ''}');
  }
}
