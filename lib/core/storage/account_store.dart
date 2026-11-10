import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../emby/emby_models.dart';

/// 多帳號管理: 所有帳號的 Token 只存系統安全區 (iOS Keychain / Android Keystore),
/// 不寫明文檔案。最多同時保存多台伺服器 / 多個使用者, 一鍵切換。
class AccountStore {
  static const _key = 'emby_accounts_v1';
  static const _activeKey = 'emby_active_account_id';
  final _secure = const FlutterSecureStorage();

  Future<List<EmbyAccount>> loadAll() async {
    final raw = await _secure.read(key: _key);
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List).map((e) => EmbyAccount.fromJson(e)).toList();
  }
  Future<void> saveAll(List<EmbyAccount> list) =>
      _secure.write(key: _key, value: jsonEncode(list.map((e) => e.toJson()).toList()));
  Future<String?> loadActiveId() => _secure.read(key: _activeKey);
  Future<void> saveActiveId(String id) => _secure.write(key: _activeKey, value: id);
}
