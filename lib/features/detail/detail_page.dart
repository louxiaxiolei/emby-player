import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../player/player_page.dart';
import '../settings/account_controller.dart';

class DetailPage extends StatefulWidget {
  final EmbyItem item; const DetailPage({super.key, required this.item});
  @override State<DetailPage> createState() => _DetailPageState();
}
class _DetailPageState extends State<DetailPage> {
  List<EmbyItem> _episodes = [];
  @override void initState() { super.initState();
    // 進詳情頁就預取 PlaybackInfo — 按下播放時幾乎零等待
    PlaybackResolver(context.read<AccountController>().active!).prefetch(widget.item.id);
    if (widget.item.type == 'Series') _loadEpisodes();
  }
  Future<void> _loadEpisodes() async {
    final client = context.read<AccountController>().client!;
    final seasons = await client.getSeasons(widget.item.id);
    if (seasons.isEmpty) return;
    final eps = await client.getEpisodes(widget.item.id, seasons.first.id);
    if (mounted) setState(() => _episodes = eps);
  }
  void _play(EmbyItem target) => Navigator.push(context,
    MaterialPageRoute(builder: (_) => PlayerPage(item: target)));
  @override Widget build(BuildContext context) {
    final client = context.read<AccountController>().client!;
    final it = widget.item;
    return Scaffold(body: CustomScrollView(slivers: [
      SliverAppBar(expandedHeight: 260, pinned: true, flexibleSpace: FlexibleSpaceBar(
        background: CachedNetworkImage(
          imageUrl: client.imageUrl(it.id, type: 'Backdrop', maxWidth: 1280),
          fit: BoxFit.cover, errorWidget: (_, __, ___) => Container(color: Colors.black)))),
      SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(it.name, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(spacing: 10, children: [
            if (it.productionYear != null) Text('${it.productionYear}'),
            if (it.communityRating != null) Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.star, size: 16, color: Colors.amber), Text(' ${it.communityRating!.toStringAsFixed(1)}')]),
            if (it.runtime != null) Text('${it.runtime!.inMinutes} 分鐘'),
            ...it.genres.map((g) => Chip(label: Text(g, style: const TextStyle(fontSize: 11)), visualDensity: VisualDensity.compact)),
          ]),
          if (it.overview != null) ...[const SizedBox(height: 12), Text(it.overview!, style: const TextStyle(color: Colors.white70, height: 1.5))],
          const SizedBox(height: 20),
          if (it.type != 'Series') SizedBox(width: double.infinity, child: FilledButton.icon(
            onPressed: () => _play(it), icon: const Icon(Icons.play_arrow),
            label: Text(it.resumePosition > Duration.zero ? '繼續播放 (剩 ${(it.runtime! - it.resumePosition).inMinutes} 分鐘)' : '播放'))),
          if (_episodes.isNotEmpty) ...[
            const Text('劇集', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ..._episodes.map((ep) => ListTile(
              title: Text('${ep.indexNumber ?? ''}. ${ep.name}'),
              subtitle: ep.overview == null ? null : Text(ep.overview!, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.play_circle_outline),
              onTap: () => _play(ep))),
          ],
        ]))),
    ]));
  }
}
