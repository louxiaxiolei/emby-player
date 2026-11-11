import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/moviepilot/mp_controller.dart';

/// MoviePilot 連結對話框 (發現頁與帳號頁共用): 地址 + MP 帳號密碼, 驗證登入成功才保存
void showMpConnectDialog(BuildContext context) {
  final url = TextEditingController(text: 'http://');
  final user = TextEditingController();
  final pw = TextEditingController();
  showDialog(context: context, builder: (ctx) => AlertDialog(
    title: const Text('連結 MoviePilot'),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: url, decoration: const InputDecoration(
        labelText: 'MoviePilot 地址', hintText: 'http://192.168.1.10:3000')),
      TextField(controller: user, decoration: const InputDecoration(labelText: 'MoviePilot 帳號')),
      TextField(controller: pw, obscureText: true, decoration: const InputDecoration(labelText: '密碼')),
      const SizedBox(height: 8),
      const Text('用於讀取你的訂閱狀態, 並可在 App 內新增/取消訂閱。',
        style: TextStyle(color: Colors.white38, fontSize: 12)),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
      FilledButton(onPressed: () async {
        try {
          await ctx.read<MpController>().connect(
            baseUrl: url.text, username: user.text, password: pw.text);
          if (ctx.mounted) Navigator.pop(ctx);
        } catch (e) {
          if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(
            SnackBar(content: Text('連結失敗: $e')));
        }
      }, child: const Text('連結')),
    ]));
}
