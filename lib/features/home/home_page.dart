import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../../widgets/poster_card.dart';
import '../detail/detail_page.dart';
import '../library/library_page.dart';
import '../settings/account_controller.dart';

class HomePage extends StatefulWidget { const HomePage({super.key}); @override State<HomePage> createState() => _HomePageState(); }
class _HomePageState extends State<HomePage> {
  List<EmbyItem> _views = [], _resume = [], _latest = [];
  bool _loading = true; String? _error;
  @override void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final client = context.read<AccountController>().client!;
    try {
      final results = await Future.wait([client.getViews(), client.getResume(), client.getLatest()]);
      if (!mounted) return;
      setState(() { _views = results[0]; _resume = results[1]; _latest = results[2]; _loading = false; });
    } catch (e) { if (mounted) setState(() { _error = '連不上伺服器, 請檢查帳號或網路\n$e'; _loading = false; }); }
  }
  void _open(EmbyItem item) => Navigator.push(context, MaterialPageRoute(builder: (_) =>
    item.type == 'CollectionFolder' || item.type == 'UserView'
      ? LibraryPage(library: item) : DetailPage(item: item)));
  @override Widget build(BuildContext context) {
    final client = context.read<AccountController>().client!;
    final resolver = PlaybackResolver(context.read<AccountController>().active!);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Padding(padding: const EdgeInsets.all(24),
      child: Text(_error!, textAlign: TextAlign.center)));
    PosterCard card(EmbyItem it) => PosterCard(item: it,
      imageUrl: client.imageUrl(it.id, tag: it.primaryImageTags['Primary']),
      onTap: () => _open(it), onFocus: () => resolver.prefetch(it.id));
    return RefreshIndicator(onRefresh: _load, child: ListView(children: [
      const Padding(padding: EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text('我的媒體庫', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold))),
      if (_views.isNotEmpty) MediaShelf(title: '媒體庫', children: _views.map(card).toList()),
      if (_resume.isNotEmpty) MediaShelf(title: '繼續觀看', children: _resume.map(card).toList()),
      if (_latest.isNotEmpty) MediaShelf(title: '最新加入', children: _latest.map(card).toList()),
      const SizedBox(height: 24),
    ]));
  }
}
