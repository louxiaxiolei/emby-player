import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'app.dart';
import 'features/settings/account_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(); // mpv 播放核心
  runApp(ChangeNotifierProvider(
    create: (_) => AccountController()..init(),
    child: const TobeyApp()));
}
