import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'mp_client.dart';
import 'mp_models.dart';

/// MoviePilot 連結狀態: 設定 + 客戶端 + 訂閱快取 (發現頁靠 tmdbId 對照已訂閱集合)
class MpController extends ChangeNotifier {
  static const _key = 'mp_config_v1';
  final _secure = const FlutterSecureStorage();
  MpConfig? config;
  MpClient? _client;
  List<MpSubscription> subscriptions = [];
  bool loadingSubs = false;
  String? subsError;
  bool get connected => config != null;
  MpClient? get client => _client;

  Set<int> get subscribedTmdbIds => subscriptions.map((s) => s.tmdbId).toSet();
  bool isSubscribed(MpMedia m) => subscriptions.any((s) => s.matches(m));
  List<MpSubscription> subsOfMedia(MpMedia m) =>
    subscriptions.where((s) => s.matches(m)).toList();

  Future<void> init() async {
    final raw = await _secure.read(key: _key);
    if (raw != null && raw.isNotEmpty) {
      config = MpConfig.fromJson(jsonDecode(raw));
      _client = MpClient(config!);
      refreshSubscriptions();
    }
    notifyListeners();
  }
  /// 連結: 先真的登入一次驗證, 成功才存設定
  Future<void> connect({required String baseUrl, required String username, required String password}) async {
    final cfg = MpConfig(
      baseUrl: baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
      username: username.trim(), password: password);
    final c = MpClient(cfg);
    await c.login();
    config = cfg; _client = c;
    await _secure.write(key: _key, value: jsonEncode(cfg.toJson()));
    notifyListeners();
    refreshSubscriptions();
  }
  Future<void> disconnect() async {
    config = null; _client = null; subscriptions = [];
    await _secure.delete(key: _key);
    notifyListeners();
  }
  Future<void> refreshSubscriptions() async {
    if (_client == null) return;
    loadingSubs = true; subsError = null; notifyListeners();
    try { subscriptions = await _client!.subscriptions(); }
    catch (e) { subsError = '$e'; }
    loadingSubs = false; notifyListeners();
  }
  Future<bool> subscribe(MpMedia m, {int? season}) async {
    if (_client == null) return false;
    final ok = await _client!.subscribe(m, season: season);
    if (ok) await refreshSubscriptions();
    return ok;
  }
  Future<bool> unsubscribe(String mediaKey, {int? season}) async {
    if (_client == null) return false;
    final ok = await _client!.unsubscribe(mediaKey, season: season);
    if (ok) await refreshSubscriptions();
    return ok;
  }
}
