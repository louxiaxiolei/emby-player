import 'package:dio/dio.dart';
import 'mp_models.dart';

/// MoviePilot-V2 API 客戶端 — 用帳號密碼登入換 JWT (與 MP 網頁端同一套),
/// 之後所有請求帶 Bearer。發現資料走 MP 的 recommend 端點 (它已代理好 TMDB,
/// App 不需要自己的 TMDB Key), 訂閱走 /api/v1/subscribe/。
class MpClient {
  final MpConfig config;
  final Dio _dio;
  String? _jwt;
  MpClient(this.config) : _dio = Dio(BaseOptions(
    baseUrl: config.baseUrl.replaceAll(RegExp(r'/+$'), ''),
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 25),
    responseType: ResponseType.json));

  /// 登入驗證: 連結設定時先呼叫一次, 成功才保存設定
  Future<void> login() async {
    final res = await _dio.post('/api/v1/login/access-token',
      data: {'username': config.username, 'password': config.password},
      options: Options(contentType: Headers.formUrlEncodedContentType));
    final token = (res.data as Map)['access_token'] as String?;
    if (token == null || token.isEmpty) throw Exception('MoviePilot 登入回應異常');
    _jwt = token;
  }
  Future<Options> _auth() async {
    if (_jwt == null) await login();
    return Options(headers: {'Authorization': 'Bearer $_jwt'});
  }
  Future<dynamic> _get(String path, {Map<String, dynamic>? query}) async {
    try {
      final res = await _dio.get(path, queryParameters: query, options: await _auth());
      return res.data;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) { // JWT 過期: 重登一次再試
        _jwt = null;
        final res = await _dio.get(path, queryParameters: query, options: await _auth());
        return res.data;
      }
      rethrow;
    }
  }
  List<MpMedia> _mediaList(dynamic data) =>
    ((data as List?) ?? []).map((e) => MpMedia.fromJson(e as Map<String, dynamic>))
      .where((m) => m.hasId && m.title.isNotEmpty).toList();

  /// 發現來源 (對應 MP 的 recommend 端點): trending/tmdbMovies/tmdbTvs/doubanMovies/doubanTvs
  Future<List<MpMedia>> recommendList(String source, int page) async {
    final path = switch (source) {
      'tmdbMovies' => '/api/v1/recommend/tmdb_movies',
      'tmdbTvs' => '/api/v1/recommend/tmdb_tvs',
      'doubanMovies' => '/api/v1/recommend/douban_movie_hot',
      'doubanTvs' => '/api/v1/recommend/douban_tv_hot',
      _ => '/api/v1/recommend/tmdb_trending',
    };
    final query = <String, dynamic>{'page': page};
    if (source.startsWith('douban')) query['count'] = 20;
    return _mediaList(await _get(path, query: query));
  }
  Future<List<MpMedia>> trending() => recommendList('trending', 1);
  Future<List<MpMedia>> hotMovies() => recommendList('tmdbMovies', 1);
  Future<List<MpMedia>> hotTvs() => recommendList('tmdbTvs', 1);

  Future<List<MpSubscription>> subscriptions() async {
    final data = await _get('/api/v1/subscribe/');
    return ((data as List?) ?? []).map((e) => MpSubscription.fromJson(e as Map<String, dynamic>))
      .where((s) => s.tmdbId > 0).toList();
  }

  /// 備援演員來源: 媒體詳情的 actors 欄位 (credits 端點空時用)
  Future<List<MpPerson>> mediaActors(MpMedia m) async {
    try {
      final data = await _get('/api/v1/media/${m.mediaKey}',
        query: {'type_name': m.isTv ? '电视剧' : '电影'});
      final list = (data as Map)['actors'] as List? ?? const [];
      return list.map((e) => MpPerson.fromJson(e as Map<String, dynamic>))
        .where((p) => p.name.isNotEmpty).take(15).toList();
    } catch (_) { return []; }
  }

  /// 演員陣容: TMDB/豆瓣各自的 credits 端點 (回傳可能是 List, 或 {cast: [...]})
  Future<List<MpPerson>> creditsFor(MpMedia m) async {
    try {
      final path = m.isDouban
        ? '/api/v1/douban/credits/${m.doubanId}/${m.isTv ? 'tv' : 'movie'}'
        : '/api/v1/tmdb/credits/${m.tmdbId}/${m.isTv ? 'tv' : 'movie'}';
      final data = await _get(path);
      final list = data is List ? data
        : (data is Map ? (data['cast'] as List?) ?? [] : const []);
      return list.map((e) => MpPerson.fromJson(e as Map<String, dynamic>))
        .where((p) => p.name.isNotEmpty).take(15).toList();
    } catch (_) { return []; }
  }

  static List<MpPerson> parsePeople(dynamic list) => list is List
    ? list.map((e) => MpPerson.fromJson(e as Map<String, dynamic>))
        .where((p) => p.name.isNotEmpty).take(15).toList()
    : const [];

  /// 媒體詳情原文 (豆瓣條目用: 裡面有 actors/cast, 可能還橋接了 tmdb_id 與完整簡介)
  Future<Map<String, dynamic>> mediaDetail(MpMedia m) async {
    try {
      final data = await _get('/api/v1/media/${m.mediaKey}',
        query: {'type_name': m.isTv ? '电视剧' : '电影'});
      return data is Map<String, dynamic> ? data : {};
    } catch (_) { return {}; }
  }

  /// 用片名搜尋 (豆瓣條目橋接 TMDB 用): MP 的 search/media 端點回 MediaInfo 清單
  Future<List<MpMedia>> searchByTitle(String title) async {
    try {
      return _mediaList(await _get('/api/v1/search/media/${Uri.encodeComponent(title)}'));
    } catch (_) { return const []; }
  }

  /// 用 TMDB ID 直接取演員 (豆瓣條目經詳情橋接到 tmdb_id 後用)
  Future<List<MpPerson>> creditsByTmdbId(int tmdbId, bool isTv) async {
    try {
      final data = await _get('/api/v1/tmdb/credits/$tmdbId/${isTv ? 'tv' : 'movie'}');
      final list = data is List ? data
        : (data is Map ? (data['cast'] as List?) ?? [] : const []);
      return parsePeople(list);
    } catch (_) { return []; }
  }

  /// 電視劇的季數 (訂閱選季用): 詳情的 season_info 是 {季號: 集數}
  Future<List<int>> tvSeasons(MpMedia m) async {
    try {
      final data = await _get('/api/v1/media/${m.mediaKey}', query: {'type_name': '电视剧'});
      final info = (data as Map)['season_info'] as Map?;
      if (info == null) return [1];
      final seasons = info.keys.map((k) => int.tryParse('$k') ?? 0).where((s) => s > 0).toList()..sort();
      return seasons.isEmpty ? [1] : seasons;
    } catch (_) { return [1]; }
  }

  Map<String, dynamic> _subscribeBody(MpMedia m, int? season) => {
    'name': m.title,
    'type': m.isTv ? '电视剧' : '电影',
    if (m.isDouban) 'doubanid': m.doubanId else 'tmdbid': m.tmdbId,
    if (m.year != null) 'year': m.year,
    if (m.isTv && season != null) 'season': season,
  };
  Future<bool> subscribe(MpMedia m, {int? season}) async {
    try {
      final res = await _dio.post('/api/v1/subscribe/',
        data: _subscribeBody(m, season), options: await _auth());
      final d = res.data;
      return d is Map ? d['success'] == true : res.statusCode == 200;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        _jwt = null; // 重登後重試一次
        final res = await _dio.post('/api/v1/subscribe/',
          data: _subscribeBody(m, season), options: await _auth());
        final d = res.data;
        return d is Map ? d['success'] == true : res.statusCode == 200;
      }
      rethrow;
    }
  }

  Future<bool> unsubscribe(String mediaKey, {int? season}) async {
    try {
      final res = await _dio.delete('/api/v1/subscribe/media/$mediaKey',
        queryParameters: {if (season != null) 'season': season}, options: await _auth());
      final d = res.data;
      return d is Map ? d['success'] == true : res.statusCode == 200;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        _jwt = null;
        final res = await _dio.delete('/api/v1/subscribe/media/$mediaKey',
          queryParameters: {if (season != null) 'season': season}, options: await _auth());
        final d = res.data;
        return d is Map ? d['success'] == true : res.statusCode == 200;
      }
      rethrow;
    }
  }
}
