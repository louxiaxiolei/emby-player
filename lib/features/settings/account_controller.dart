import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import '../../core/emby/emby_client.dart';
import '../../core/emby/emby_models.dart';
import '../../core/storage/account_store.dart';

/// 全域帳號狀態: 目前啟用帳號 + 對應的 EmbyClient / PlaybackResolver 快取
class AccountController extends ChangeNotifier {
  final _store = AccountStore();
  List<EmbyAccount> accounts = [];
  EmbyAccount? active;
  EmbyClient? get client => active == null ? null : EmbyClient(active!);
  bool get hasAccount => active != null;

  Future<void> init() async {
    accounts = await _store.loadAll();
    final activeId = await _store.loadActiveId();
    active = accounts.where((a) => a.id == activeId).firstOrNull ?? accounts.firstOrNull;
    notifyListeners();
  }
  Future<void> addAndActivate({required String serverUrl, required String username, required String password}) async {
    const uuid = Uuid();
    final acc = await EmbyClient.login(serverUrl: serverUrl, username: username, password: password,
      localId: uuid.v4(), deviceId: uuid.v4());
    accounts = [...accounts, acc];
    await _store.saveAll(accounts);
    await switchTo(acc);
  }
  Future<void> switchTo(EmbyAccount acc) async {
    active = acc; await _store.saveActiveId(acc.id); notifyListeners();
  }
  Future<void> remove(EmbyAccount acc) async {
    accounts = accounts.where((a) => a.id != acc.id).toList();
    if (active?.id == acc.id) active = accounts.firstOrNull;
    await _store.saveAll(accounts);
    if (active != null) await _store.saveActiveId(active!.id);
    notifyListeners();
  }
}
