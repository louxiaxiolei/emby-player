import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'core/theme/app_theme.dart';
import 'features/discover/discover_page.dart';
import 'features/home/home_page.dart';
import 'features/search/search_page.dart';
import 'features/settings/account_controller.dart';
import 'features/settings/accounts_page.dart';

class TobeyApp extends StatelessWidget {
  const TobeyApp({super.key});
  @override Widget build(BuildContext context) => MaterialApp(
    title: 'Tobey Player', debugShowCheckedModeBanner: false,
    theme: AppTheme.dark, home: const _Shell());
}

class _Shell extends StatefulWidget { const _Shell(); @override State<_Shell> createState() => _ShellState(); }
class _ShellState extends State<_Shell> {
  int _idx = 1; // 預設落在首頁 (發現是第一個分頁)
  @override Widget build(BuildContext context) {
    final ctrl = context.watch<AccountController>();
    if (!ctrl.hasAccount) return const AccountsPage(isFirstRun: true);
    final pages = [const DiscoverPage(), const HomePage(), const SearchPage(), const AccountsPage()];
    return Scaffold(body: pages[_idx], bottomNavigationBar: NavigationBar(
      selectedIndex: _idx, onDestinationSelected: (i) => setState(() => _idx = i),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.explore_outlined), selectedIcon: Icon(Icons.explore), label: '發現'),
        NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: '首頁'),
        NavigationDestination(icon: Icon(Icons.search), label: '搜尋'),
        NavigationDestination(icon: Icon(Icons.switch_account_outlined), label: '帳號'),
      ]));
  }
}
