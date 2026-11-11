import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'app.dart';
import 'core/download/download_manager.dart';
import 'core/moviepilot/mp_controller.dart';
import 'features/settings/account_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(); // mpv 播放核心
  runApp(MultiProvider(providers: [
    ChangeNotifierProvider(create: (_) => AccountController()..init()),
    ChangeNotifierProvider(create: (_) => MpController()..init()),
    ChangeNotifierProvider(create: (_) => DownloadManager()),
  ], child: const TobeyApp()));
}
