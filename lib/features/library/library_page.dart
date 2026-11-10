import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/emby/emby_models.dart';
import '../../widgets/poster_card.dart';
import '../detail/detail_page.dart';
import '../settings/account_controller.dart';

/// 媒體庫資訊頁: 海報牆 + 分頁載入 + 依名稱/年份排序切換
class LibraryPage extends StatefulWidget {
  final EmbyItem library; const LibraryPage({super.key, required this.library});
  @override State<LibraryPage> createState() => _LibraryPageState();
}
class _LibraryPageState extends State<LibraryPage> {
  final _items = <EmbyItem>[]; bool _loading = true, _hasMore = true; String _sort = 'SortName';
  final _scroll = ScrollController();
  @override void initState() { super.initState(); _scroll.addListener(() {
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600 && _hasMore && !_loading) _loadMore();
  }); _loadMore(); }
  Future<void> _loadMore() async {
    setState(() => _loading = true);
    final client = context.read<AccountController>().client!;
    final page = await client.getItems(parentId: widget.library.id,
      types: 'Movie,Series', sortBy: _sort, startIndex: _items.length);
    if (!mounted) return;
    setState(() { _items.addAll(page); _hasMore = page.length >= 60; _loading = false; });
  }
  @override Widget build(BuildContext context) {
    final client = context.read<AccountController>().client!;
    return Scaffold(appBar: AppBar(title: Text(widget.library.name), actions: [
      PopupMenuButton<String>(initialValue: _sort, onSelected: (v) => setState(() { _sort = v; _items.clear(); _hasMore = true; _loadMore(); }),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'SortName', child: Text('依名稱')),
          PopupMenuItem(value: 'PremiereDate', child: Text('依上映日期')),
          PopupMenuItem(value: 'DateCreated', child: Text('依加入日期')),
        ], icon: const Icon(Icons.sort)),
    ]), body: GridView.builder(controller: _scroll, padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3, childAspectRatio: 0.52, crossAxisSpacing: 12, mainAxisSpacing: 12),
      itemCount: _items.length + (_loading ? 1 : 0),
      itemBuilder: (_, i) { if (i >= _items.length) return const Center(child: CircularProgressIndicator());
        final it = _items[i];
        return PosterCard(item: it, width: double.infinity,
          imageUrl: client.imageUrl(it.id, tag: it.primaryImageTags['Primary']),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DetailPage(item: it))));
      }));
  }
}
