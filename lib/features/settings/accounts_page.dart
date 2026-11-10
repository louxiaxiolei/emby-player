import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'account_controller.dart';

/// 多帳號管理頁: 新增 (伺服器網址+帳密登入) / 切換 / 刪除
class AccountsPage extends StatelessWidget {
  final bool isFirstRun;
  const AccountsPage({super.key, this.isFirstRun = false});
  void _showAddDialog(BuildContext context) {
    final url = TextEditingController(text: 'http://');
    final user = TextEditingController(); final pw = TextEditingController();
    showDialog(context: context, builder: (ctx) => AlertDialog(
      title: const Text('新增 Emby 帳號'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: url, decoration: const InputDecoration(labelText: '伺服器網址', hintText: 'http://192.168.1.10:8096')),
        TextField(controller: user, decoration: const InputDecoration(labelText: '使用者名稱')),
        TextField(controller: pw, obscureText: true, decoration: const InputDecoration(labelText: '密碼')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
        FilledButton(onPressed: () async {
          try {
            await context.read<AccountController>().addAndActivate(
              serverUrl: url.text.trim(), username: user.text.trim(), password: pw.text);
            if (ctx.mounted) Navigator.pop(ctx);
          } catch (e) { if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(
            SnackBar(content: Text('登入失敗: $e'))); }
        }, child: const Text('登入並新增')),
      ]));
  }
  @override Widget build(BuildContext context) {
    final ctrl = context.watch<AccountController>();
    return Scaffold(
      appBar: AppBar(title: const Text('帳號管理')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showAddDialog(context), icon: const Icon(Icons.add), label: const Text('新增帳號')),
      body: ctrl.accounts.isEmpty
        ? const Center(child: Text('還沒有帳號\n點右下角新增你的第一台 Emby 伺服器', textAlign: TextAlign.center))
        : ListView(children: ctrl.accounts.map((acc) => ListTile(
            leading: CircleAvatar(backgroundImage: NetworkImage(acc.avatarUrl),
              onBackgroundImageError: (_, __) {}, child: const Icon(Icons.person)),
            title: Text('${acc.serverName} · ${acc.username}'),
            subtitle: Text(acc.serverUrl),
            trailing: acc.id == ctrl.active?.id
              ? const Chip(label: Text('使用中')) 
              : TextButton(onPressed: () => ctrl.switchTo(acc), child: const Text('切換')),
            onLongPress: () => ctrl.remove(acc),
          )).toList()),
    );
  }
}
