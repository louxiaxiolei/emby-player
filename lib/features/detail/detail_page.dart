import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../../core/theme/app_theme.dart';
import '../player/player_page.dart';
import '../settings/account_controller.dart';

/// 詳情頁 (v2 視覺改版):
/// 大背圖 + 底部漸層融入背景 → 海報/標題/資訊列 → 漸層播放鈕 (+續播進度)
/// → 劇集卡片 (帶縮圖) → 簡介移到下方 → 詳細資訊列表收尾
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
    final isSeries = it.type == 'Series';
    final playTarget = isSeries ? (_episodes.isNotEmpty ? _episodes.first : null) : it;
    return Scaffold(body: CustomScrollView(slivers: [
      // ----  Hero 背圖: 高度拉大, 底部漸層融入頁面背景 ----
      SliverAppBar(expandedHeight: 300, pinned: true, stretch: true,
        backgroundColor: AppTheme.bg,
        flexibleSpace: FlexibleSpaceBar(background: Stack(fit: StackFit.expand, children: [
          CachedNetworkImage(
            imageUrl: client.imageUrl(it.id, type: 'Backdrop', maxWidth: 1280),
            fit: BoxFit.cover,
            placeholder: (_, __) => Container(color: AppTheme.surface),
            errorWidget: (_, __, ___) => Container(color: AppTheme.surface)),
          const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            stops: [0.35, 0.75, 1.0],
            colors: [Colors.transparent, Color(0x990B0B10), AppTheme.bg]))),
        ]))),
      SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // ---- 海報 + 標題 + 資訊 ----
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(decoration: BoxDecoration(borderRadius: AppTheme.posterRadius,
              boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16, offset: Offset(0, 6))]),
              child: ClipRRect(borderRadius: AppTheme.posterRadius, child: SizedBox(width: 104,
                child: AspectRatio(aspectRatio: 2 / 3, child: CachedNetworkImage(
                  imageUrl: client.imageUrl(it.id, tag: it.primaryImageTags['Primary']),
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) => Container(color: AppTheme.surface,
                    child: const Icon(Icons.movie_outlined, color: Colors.white24))))))),
            const SizedBox(width: 16),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(it.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, height: 1.2)),
              if (it.seriesName != null) Padding(padding: const EdgeInsets.only(top: 4),
                child: Text(it.seriesName!, style: const TextStyle(color: Colors.white54, fontSize: 13))),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (it.productionYear != null) _MetaChip(icon: Icons.calendar_today_outlined, text: '${it.productionYear}'),
                if (it.communityRating != null) _MetaChip(icon: Icons.star, iconColor: Colors.amber,
                  text: it.communityRating!.toStringAsFixed(1)),
                if (it.runtime != null) _MetaChip(icon: Icons.schedule_outlined, text: '${it.runtime!.inMinutes} 分鐘'),
                if (isSeries && _episodes.isNotEmpty) _MetaChip(icon: Icons.video_library_outlined, text: '${_episodes.length} 集'),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 6, runSpacing: 6, children: it.genres.map((g) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white24)),
                child: Text(g, style: const TextStyle(fontSize: 11, color: Colors.white70)))).toList()),
            ])),
          ]),
          const SizedBox(height: 22),
          // ---- 漸層播放鈕 + 續播進度 ----
          if (playTarget != null) ...[
            DecoratedBox(
              decoration: BoxDecoration(gradient: AppTheme.gradient, borderRadius: BorderRadius.circular(14),
                boxShadow: [BoxShadow(color: AppTheme.accent.withOpacity(0.35), blurRadius: 16, offset: const Offset(0, 6))]),
              child: Material(color: Colors.transparent, child: InkWell(
                borderRadius: BorderRadius.circular(14), onTap: () => _play(playTarget),
                child: Padding(padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 26),
                    const SizedBox(width: 6),
                    Text(_playLabel(it, playTarget, isSeries),
                      style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                  ])))),
            ),
            if (!isSeries && it.playedPercentage > 0) ...[
              const SizedBox(height: 10),
              ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
                value: it.playedPercentage, minHeight: 4,
                backgroundColor: Colors.white12, color: AppTheme.accent2)),
            ],
          ],
          // ---- 劇集 (卡片式, 帶縮圖) ----
          if (_episodes.isNotEmpty) ...[
            const SizedBox(height: 26),
            const _SectionTitle('劇集'),
            const SizedBox(height: 10),
            ..._episodes.map((ep) => _EpisodeCard(
              episode: ep,
              thumbUrl: client.imageUrl(ep.id, maxWidth: 480, tag: ep.primaryImageTags['Primary']),
              onTap: () => _play(ep))),
          ],
          // ---- 簡介 (依使用者要求移到下方) ----
          if (it.overview != null && it.overview!.isNotEmpty) ...[
            const SizedBox(height: 26),
            const _SectionTitle('簡介'),
            const SizedBox(height: 8),
            Text(it.overview!, style: const TextStyle(color: Colors.white70, height: 1.6, fontSize: 14)),
          ],
          // ---- 詳細資訊 ----
          const SizedBox(height: 26),
          const _SectionTitle('詳細資訊'),
          const SizedBox(height: 6),
          if (it.productionYear != null) _InfoRow('上映年份', '${it.productionYear}'),
          if (it.genres.isNotEmpty) _InfoRow('類型', it.genres.join('、')),
          if (it.runtime != null) _InfoRow('片長', '${it.runtime!.inMinutes} 分鐘'),
          if (it.communityRating != null) _InfoRow('評分', it.communityRating!.toStringAsFixed(1)),
          _InfoRow('類別', _typeLabel(it.type)),
        ]))),
    ]));
  }

  String _playLabel(EmbyItem it, EmbyItem target, bool isSeries) {
    if (isSeries) return '播放第一集';
    if (it.resumePosition > Duration.zero && it.runtime != null) {
      return '繼續播放 · 剩 ${(it.runtime! - it.resumePosition).inMinutes} 分鐘';
    }
    return '播放';
  }
  String _typeLabel(String type) => switch (type) {
    'Movie' => '電影', 'Series' => '劇集', 'Episode' => '單集', _ => type };
}

class _MetaChip extends StatelessWidget {
  final IconData icon; final String text; final Color? iconColor;
  const _MetaChip({required this.icon, required this.text, this.iconColor});
  @override Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(color: AppTheme.surface, borderRadius: BorderRadius.circular(9)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 13, color: iconColor ?? Colors.white60),
      const SizedBox(width: 5),
      Text(text, style: const TextStyle(fontSize: 12, color: Colors.white70)),
    ]));
}

class _SectionTitle extends StatelessWidget {
  final String text; const _SectionTitle(this.text);
  @override Widget build(BuildContext context) => Row(children: [
    Container(width: 4, height: 18, decoration: BoxDecoration(
      gradient: AppTheme.gradient, borderRadius: BorderRadius.circular(2))),
    const SizedBox(width: 8),
    Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
  ]);
}

class _InfoRow extends StatelessWidget {
  final String label; final String value;
  const _InfoRow(this.label, this.value);
  @override Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: 76, child: Text(label, style: const TextStyle(color: Colors.white38, fontSize: 13))),
      Expanded(child: Text(value, style: const TextStyle(color: Colors.white70, fontSize: 13))),
    ]));
}

class _EpisodeCard extends StatelessWidget {
  final EmbyItem episode; final String thumbUrl; final VoidCallback onTap;
  const _EpisodeCard({required this.episode, required this.thumbUrl, required this.onTap});
  @override Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 10), elevation: 0,
    clipBehavior: Clip.antiAlias,
    child: InkWell(onTap: onTap, child: Row(children: [
      SizedBox(width: 128, child: AspectRatio(aspectRatio: 16 / 9, child: Stack(fit: StackFit.expand, children: [
        CachedNetworkImage(imageUrl: thumbUrl, fit: BoxFit.cover,
          errorWidget: (_, __, ___) => Container(color: AppTheme.surface)),
        const Center(child: Icon(Icons.play_circle_fill, color: Colors.white70, size: 30)),
        if (episode.playedPercentage > 0) Positioned(left: 0, right: 0, bottom: 0,
          child: LinearProgressIndicator(value: episode.playedPercentage, minHeight: 3,
            backgroundColor: Colors.black45, color: AppTheme.accent2)),
      ]))),
      Expanded(child: Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${episode.indexNumber ?? ''}. ${episode.name}',
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          if (episode.runtime != null) Padding(padding: const EdgeInsets.only(top: 3),
            child: Text('${episode.runtime!.inMinutes} 分鐘',
              style: const TextStyle(color: Colors.white38, fontSize: 11))),
          if (episode.overview != null) Padding(padding: const EdgeInsets.only(top: 4),
            child: Text(episode.overview!, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white54, fontSize: 12, height: 1.35))),
        ]))),
    ])));
}
