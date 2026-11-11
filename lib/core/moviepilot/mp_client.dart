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
      .where((m) => m.tmdbId > 0 && m.title.isNotEmpty).toList();

  Future<List<MpMedia>> trending() async => _mediaList(await _get('/api/v1/recommend/tmdb_trending', query: {'page': 1}));
  Future<List<MpMedia>> hotMovies() async => _mediaList(await _get('/api/v1/recommend/tmdb_movies', query: {'page': 1}));
  Future<List<MpMedia>> hotTvs() async => _mediaList(await _get('/api/v1/recommend/tmdb_tvs', query: {'page': 1}));

  Future<List<MpSubscription>> subscriptions() async {
    final data = await _get('/api/v1/subscribe/');
    return ((data as List?) ?? []).map((e) => MpSubscription.fromJson(e as Map<String, dynamic>))
      .where((s) => s.tmdbId > 0).toList();
  }

  /// 備援演員來源: 媒體詳情的 actors 欄位 (credits 端點空時用)
  Future<List<MpPerson>> mediaActors(int tmdbId, bool isTv) async {
    try {
      final data = await _get('/api/v1/media/tmdb:$tmdbId',
        query: {'type_name': isTv ? '电视剧' : '电影'});
      final list = (data as Map)['actors'] as List? ?? const [];
      return list.map((e) => MpPerson.fromJson(e as Map<String, dynamic>))
        .where((p) => p.name.isNotEmpty).take(15).toList();
    } catch (_) { return []; }
  }

  /// 演員陣容: MP 的 TMDB credits 端點 (回傳可能是 List, 或 {cast: [...]})
  Future<List<MpPerson>> credits(int tmdbId, bool isTv) async {
    try {
      final data = await _get('/api/v1/tmdb/credits/$tmdbId/${isTv ? 'tv' : 'movie'}');
      final list = data is List ? data
        : (data is Map ? (data['cast'] as List?) ?? [] : const []);
      return list.map((e) => MpPerson.fromJson(e as Map<String, dynamic>))
        .where((p) => p.name.isNotEmpty).take(15).toList();
    } catch (_) { return []; }
  }

  /// 電視劇的季數 (訂閱選季用): 詳情的 season_info 是 {季號: 集數}
  Future<List<int>> tvSeasons(int tmdbId) async {
    try {
      final data = await _get('/api/v1/media/tmdb:$tmdbId', query: {'type_name': '电视剧'});
      final info = (data as Map)['season_info'] as Map?;
      if (info == null) return [1];
      final seasons = info.keys.map((k) => int.tryParse('$k') ?? 0).where((s) => s > 0).toList()..sort();
      return seasons.isEmpty ? [1] : seasons;
    } catch (_) { return [1]; }
  }

  Future<bool> subscribe(MpMedia m, {int? season}) async {
    try {
      final res = await _dio.post('/api/v1/subscribe/', data: {
        'name': m.title,
        'type': m.isTv ? '电视剧' : '电影',
        'tmdbid': m.tmdbId,
        if (m.year != null) 'year': m.year,
        if (m.isTv && season != null) 'season': season,
      }, options: await _auth());
      final d = res.data;
      return d is Map ? d['success'] == true : res.statusCode == 200;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        _jwt = null; // 重登後重試一次
        final res = await _dio.post('/api/v1/subscribe/', data: {
          'name': m.title, 'type': m.isTv ? '电视剧' : '电影', 'tmdbid': m.tmdbId,
          if (m.year != null) 'year': m.year,
          if (m.isTv && season != null) 'season': season,
        }, options: await _auth());
        final d = res.data;
        return d is Map ? d['success'] == true : res.statusCode == 200;
      }
      rethrow;
    }
  }

  Future<bool> unsubscribe(int tmdbId, {int? season}) async {
    try {
      final res = await _dio.delete('/api/v1/subscribe/media/tmdb:$tmdbId',
        queryParameters: {if (season != null) 'season': season}, options: await _auth());
      final d = res.data;
      return d is Map ? d['success'] == true : res.statusCode == 200;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        _jwt = null;
        final res = await _dio.delete('/api/v1/subscribe/media/tmdb:$tmdbId',
          queryParameters: {if (season != null) 'season': season}, options: await _auth());
        final d = res.data;
        return d is Map ? d['success'] == true : res.statusCode == 200;
      }
      rethrow;
    }
  }
}
