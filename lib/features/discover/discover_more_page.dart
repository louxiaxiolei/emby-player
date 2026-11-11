import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/moviepilot/mp_controller.dart';
import '../../core/moviepilot/mp_models.dart';
import '../../core/theme/app_theme.dart';
import 'discover_detail_page.dart';

/// 發現「更多」頁: 單一來源的分頁海報牆, 滑到底自動載下一頁 (MP recommend 的 page 參數),
/// 訂閱徽章即時對照 (含豆瓣 ID 的訂閱)。
class DiscoverMorePage extends StatefulWidget {
  final String source;
  final String title;
  const DiscoverMorePage({super.key, required this.source, required this.title});
  @override State<DiscoverMorePage> createState() => _DiscoverMorePageState();
}
class _DiscoverMorePageState extends State<DiscoverMorePage> {
  final List<MpMedia> _items = [];
  final _scroll = ScrollController();
  int _page = 0;
  bool _loading = false;
  bool _ended = false;
  String? _error;
  @override void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600) _loadMore();
    });
    _loadMore();
  }
  @override void dispose() { _scroll.dispose(); super.dispose(); }
  Future<void> _loadMore() async {
    if (_loading || _ended) return;
    final client = context.read<MpController>().client;
    if (client == null) return;
    setState(() => _loading = true);
    try {
      final list = await client.recommendList(widget.source, _page + 1);
      if (!mounted) return;
      setState(() {
        _page += 1;
        final seen = _items.map((e) => e.mediaKey).toSet();
        _items.addAll(list.where((m) => seen.add(m.mediaKey)));
        if (list.length < 10) _ended = true;
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { _error = '$e'; _loading = false; });
    }
  }
  @override Widget build(BuildContext context) {
    final mp = context.watch<MpController>();
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: _items.isEmpty && _loading
        ? const Center(child: CircularProgressIndicator())
        : _items.isEmpty
          ? Center(child: Text(_error ?? '沒有更多內容',
              style: const TextStyle(color: Colors.white54)))
          : GridView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3, mainAxisSpacing: 16, crossAxisSpacing: 12,
                childAspectRatio: 0.52),
              itemCount: _items.length + (_ended ? 0 : 1),
              itemBuilder: (_, i) {
                if (i >= _items.length) {
                  return const Center(child: Padding(padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(strokeWidth: 2)));
                }
                final m = _items[i];
                final subscribed = mp.isSubscribed(m);
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  InkWell(onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => DiscoverDetailPage(media: m))),
                    borderRadius: AppTheme.posterRadius,
                    child: ClipRRect(borderRadius: AppTheme.posterRadius,
                      child: AspectRatio(aspectRatio: 2/3, child: Stack(fit: StackFit.expand, children: [
                        if (m.posterUrl != null) CachedNetworkImage(imageUrl: m.posterUrl!, httpHeaders: m.posterHeaders,
                          fit: BoxFit.cover,
                          placeholder: (_, __) => Container(color: AppTheme.surface),
                          errorWidget: (_, __, ___) => Container(color: AppTheme.surface,
                            child: const Icon(Icons.movie_outlined, size: 34, color: Colors.white24)))
                        else Container(color: AppTheme.surface,
                          child: const Icon(Icons.movie_outlined, size: 34, color: Colors.white24)),
                        if (subscribed) Positioned(top: 6, right: 6, child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(color: Colors.green.shade600,
                            borderRadius: BorderRadius.circular(9)),
                          child: const Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.check, size: 11, color: Colors.white),
                            SizedBox(width: 2),
                            Text('已訂閱', style: TextStyle(color: Colors.white,
                              fontSize: 10.5, fontWeight: FontWeight.bold))]))),
                      ])))),
                  const SizedBox(height: 6),
                  Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, height: 1.25)),
                  if (m.year != null) Text(m.year!,
                    style: const TextStyle(fontSize: 11, color: Colors.white54)),
                ]);
              }),
    );
  }
}
