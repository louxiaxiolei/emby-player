import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/emby/emby_models.dart';
import '../../widgets/poster_card.dart';
import '../detail/detail_page.dart';
import '../settings/account_controller.dart';

class SearchPage extends StatefulWidget { const SearchPage({super.key}); @override State<SearchPage> createState() => _SearchPageState(); }
class _SearchPageState extends State<SearchPage> {
  List<EmbyItem> _results = []; bool _searching = false;
  Future<void> _search(String q) async {
    if (q.trim().isEmpty) { setState(() => _results = []); return; }
    setState(() => _searching = true);
    final client = context.read<AccountController>().client!;
    final r = await client.getItems(search: q, types: 'Movie,Series');
    if (mounted) setState(() { _results = r; _searching = false; });
  }
  @override Widget build(BuildContext context) {
    final client = context.read<AccountController>().client!;
    return Scaffold(appBar: AppBar(title: TextField(autofocus: false,
      decoration: const InputDecoration(hintText: '搜尋電影、劇集…', border: InputBorder.none),
      onSubmitted: _search, textInputAction: TextInputAction.search)),
      body: _searching ? const Center(child: CircularProgressIndicator())
        : GridView.builder(padding: const EdgeInsets.all(16),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3, childAspectRatio: 0.52, crossAxisSpacing: 12, mainAxisSpacing: 12),
            itemCount: _results.length,
            itemBuilder: (_, i) { final it = _results[i];
              return PosterCard(item: it, width: double.infinity,
                imageUrl: client.imageUrl(it.id, tag: it.primaryImageTags['Primary']),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DetailPage(item: it)))); }));
  }
}
