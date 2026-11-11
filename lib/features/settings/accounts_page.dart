import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/download/download_manager.dart';
import '../../core/moviepilot/mp_controller.dart';
import '../discover/mp_connect_dialog.dart';
import '../downloads/downloads_page.dart';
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
    final mp = context.watch<MpController>();
    return Scaffold(
      appBar: AppBar(title: const Text('帳號管理')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showAddDialog(context), icon: const Icon(Icons.add), label: const Text('新增帳號')),
      body: ListView(children: [
        const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text('Emby 帳號', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white70))),
        if (ctrl.accounts.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Text(
            '還沒有帳號\n點右下角新增你的第一台 Emby 伺服器', textAlign: TextAlign.center)),
        ...ctrl.accounts.map((acc) => ListTile(
            leading: CircleAvatar(backgroundImage: NetworkImage(acc.avatarUrl),
              onBackgroundImageError: (_, __) {}, child: const Icon(Icons.person)),
            title: Text('${acc.serverName} · ${acc.username}'),
            subtitle: Text(acc.serverUrl),
            trailing: acc.id == ctrl.active?.id
              ? const Chip(label: Text('使用中'))
              : TextButton(onPressed: () => ctrl.switchTo(acc), child: const Text('切換')),
            onLongPress: () => ctrl.remove(acc),
          )),
        const Divider(height: 32),
        const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Text('下載', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white70))),
        Builder(builder: (ctx) {
          final dm = ctx.watch<DownloadManager>();
          return ListTile(
            leading: const CircleAvatar(child: Icon(Icons.download_rounded)),
            title: const Text('背景下載'),
            subtitle: Text(dm.tasks.isEmpty ? '尚無下載' :
              (dm.activeCount > 0 ? '${dm.activeCount} 個下載中 · 共 ${dm.tasks.length} 個' : '共 ${dm.tasks.length} 個任務')),
            trailing: const Icon(Icons.chevron_right, color: Colors.white38),
            onTap: () => Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => const DownloadsPage())),
          );
        }),
        const Divider(height: 32),
        const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Text('MoviePilot', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white70))),
        if (!mp.connected)
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.link_off)),
            title: const Text('尚未連結'),
            subtitle: const Text('連結後發現頁會標出你的訂閱狀態'),
            trailing: FilledButton.tonal(onPressed: () => showMpConnectDialog(context),
              child: const Text('連結')),
          )
        else
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.smart_display_outlined)),
            title: Text('已連結 · ${mp.config!.username}'),
            subtitle: Text('${mp.config!.baseUrl}\n目前 ${mp.subscriptions.length} 個訂閱'),
            isThreeLine: true,
            trailing: TextButton(
              onPressed: () async {
                final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
                  title: const Text('中斷 MoviePilot 連結?'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('中斷')),
                  ]));
                if (yes == true) mp.disconnect();
              },
              child: const Text('中斷連結')),
          ),
        const SizedBox(height: 24),
      ]),
    );
  }
}
