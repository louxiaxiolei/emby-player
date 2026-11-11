import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/emby/emby_client.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../../core/theme/app_theme.dart';
import '../../widgets/poster_card.dart';
import '../detail/detail_page.dart';
import '../library/library_page.dart';
import '../settings/account_controller.dart';

/// 首頁: 電影感 Hero 輪播 (繼續觀看/最新加入混排) + 繼續觀看寬卡 + 最新加入海報 + 媒體庫。
/// 版式刻意去模板感: 大背圖漸層融入背景、左下資訊塊、白色播放丸、細進度線、節制留白。
class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override State<HomePage> createState() => _HomePageState();
}
class _HomePageState extends State<HomePage> {
  List<EmbyItem> _views = [], _resume = [], _latest = [];
  bool _loading = true;
  String? _error;
  final _heroCtrl = PageController();
  Timer? _heroTimer;
  int _heroPage = 0;
  @override void initState() { super.initState(); _load(); }
  @override void dispose() { _heroTimer?.cancel(); _heroCtrl.dispose(); super.dispose(); }
  Future<void> _load() async {
    final client = context.read<AccountController>().client!;
    try {
      final results = await Future.wait([client.getViews(), client.getResume(), client.getLatest()]);
      if (!mounted) return;
      setState(() { _views = results[0]; _resume = results[1]; _latest = results[2]; _loading = false; });
      _startHeroTimer();
    } catch (e) {
      if (mounted) setState(() { _error = '連不上伺服器, 請檢查帳號或網路\n$e'; _loading = false; });
    }
  }
  List<EmbyItem> get _heroItems {
    final seen = <String>{};
    final out = <EmbyItem>[];
    for (final it in [..._resume, ..._latest]) {
      if (seen.add(it.id)) out.add(it);
      if (out.length >= 6) break;
    }
    return out;
  }
  void _startHeroTimer() {
    _heroTimer?.cancel();
    if (_heroItems.length < 2) return;
    _heroTimer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted || !_heroCtrl.hasClients) return;
      final next = (_heroPage + 1) % _heroItems.length;
      _heroCtrl.animateToPage(next, duration: const Duration(milliseconds: 650), curve: Curves.easeInOut);
    });
  }
  void _open(EmbyItem item) {
    PlaybackResolver(context.read<AccountController>().active!).prefetch(item.id);
    Navigator.push(context, MaterialPageRoute(builder: (_) =>
      item.type == 'CollectionFolder' || item.type == 'UserView'
        ? LibraryPage(library: item) : DetailPage(item: item)));
  }
  String _typeLabel(EmbyItem it) => switch (it.type) {
    'Movie' => '電影', 'Series' => '劇集', 'Episode' => '劇集', _ => it.type };
  @override Widget build(BuildContext context) {
    final client = context.read<AccountController>().client!;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return Center(child: Padding(padding: const EdgeInsets.all(24),
      child: Text(_error!, textAlign: TextAlign.center)));
    final heroes = _heroItems;
    return RefreshIndicator(onRefresh: _load, child: CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (heroes.isNotEmpty) SliverToBoxAdapter(child: _hero(context, client, heroes)),
        if (_resume.isNotEmpty) ...[
          SliverToBoxAdapter(child: _header('繼續觀看')),
          SliverToBoxAdapter(child: SizedBox(height: 218, child: ListView.separated(
            scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: _resume.length, separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (_, i) => _resumeCard(client, _resume[i])))),
        ],
        if (_latest.isNotEmpty) ...[
          SliverToBoxAdapter(child: _header('最新加入')),
          SliverToBoxAdapter(child: SizedBox(height: 208, child: ListView.separated(
            scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: _latest.length, separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) => PosterCard(item: _latest[i], width: 124,
              imageUrl: client.imageUrl(_latest[i].id, tag: _latest[i].primaryImageTags['Primary']),
              onTap: () => _open(_latest[i]))))),
        ],
        if (_views.isNotEmpty) ...[
          SliverToBoxAdapter(child: _header('媒體庫')),
          SliverToBoxAdapter(child: SizedBox(height: 208, child: ListView.separated(
            scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: _views.length, separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) => PosterCard(item: _views[i], width: 124,
              imageUrl: client.imageUrl(_views[i].id, tag: _views[i].primaryImageTags['Primary']),
              onTap: () => _open(_views[i]))))),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 28)),
      ]));
  }
  Widget _header(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 26, 20, 12),
    child: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: 0.3)));
  Widget _hero(BuildContext context, EmbyClient client, List<EmbyItem> items) => SizedBox(
    height: 448, child: Stack(children: [
      PageView.builder(controller: _heroCtrl, itemCount: items.length,
        onPageChanged: (i) { setState(() => _heroPage = i); _startHeroTimer(); },
        itemBuilder: (_, i) => _heroSlide(client, items[i])),
      if (items.length > 1) Positioned(right: 20, bottom: 22, child: Row(children: [
        for (var i = 0; i < items.length; i++) AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          margin: const EdgeInsets.only(left: 5),
          width: i == _heroPage ? 18 : 6, height: 6,
          decoration: BoxDecoration(color: i == _heroPage ? Colors.white : Colors.white30,
            borderRadius: BorderRadius.circular(3))),
      ])),
    ]));
  Widget _heroSlide(EmbyClient client, EmbyItem it) {
    final isResume = it.playedPercentage > 0;
    final title = it.type == 'Episode' && it.seriesName != null ? it.seriesName! : it.name;
    final meta = <String>[
      if (isResume) '繼續觀看' else '最新加入',
      if (it.productionYear != null) '${it.productionYear}',
      _typeLabel(it),
      if (it.communityRating != null) '★ ${it.communityRating!.toStringAsFixed(1)}',
      if (it.type == 'Episode' && it.parentIndexNumber != null && it.indexNumber != null)
        'S${it.parentIndexNumber} E${it.indexNumber}',
    ].join('  ·  ');
    return Stack(fit: StackFit.expand, children: [
      CachedNetworkImage(
        imageUrl: client.imageUrl(it.id, type: 'Backdrop', maxWidth: 1280, tag: it.primaryImageTags['Backdrop']),
        fit: BoxFit.cover,
        errorWidget: (_, __, ___) => CachedNetworkImage(
          imageUrl: client.imageUrl(it.id, maxWidth: 800, tag: it.primaryImageTags['Primary']),
          fit: BoxFit.cover, errorWidget: (_, __, ___) => Container(color: AppTheme.surface))),
      const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [Colors.transparent, Color(0x66000000), AppTheme.bg],
        stops: [0.35, 0.72, 1.0]))),
      Positioned(left: 20, right: 20, bottom: 20, child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(meta, style: const TextStyle(color: Colors.white70, fontSize: 12.5, letterSpacing: 0.4)),
          const SizedBox(height: 7),
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 27, fontWeight: FontWeight.w800, height: 1.12,
              shadows: [Shadow(color: Colors.black54, blurRadius: 12)])),
          if (it.overview != null && it.overview!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(it.overview!, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.45)),
          ],
          const SizedBox(height: 14),
          Row(children: [
            Material(color: Colors.white, borderRadius: BorderRadius.circular(24),
              child: InkWell(borderRadius: BorderRadius.circular(24), onTap: () => _open(it),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.play_arrow, color: Colors.black, size: 20),
                    const SizedBox(width: 3),
                    Text(isResume ? '繼續播放' : '播放',
                      style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700, fontSize: 14.5)),
                  ])))),
            if (isResume) ...[
              const SizedBox(width: 14),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ClipRRect(borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(value: it.playedPercentage, minHeight: 3,
                    backgroundColor: Colors.white24, color: Colors.white)),
                const SizedBox(height: 5),
                Text('已看 ${(it.playedPercentage * 100).round()}%',
                  style: const TextStyle(color: Colors.white60, fontSize: 11.5)),
              ])),
            ],
          ]),
        ])),
    ]);
  }
  Widget _resumeCard(EmbyClient client, EmbyItem it) {
    final title = it.type == 'Episode' && it.seriesName != null ? it.seriesName! : it.name;
    final sub = it.type == 'Episode'
      ? 'S${it.parentIndexNumber ?? '-'} E${it.indexNumber ?? '-'} · ${it.name}'
      : '${it.productionYear ?? ''}';
    return SizedBox(width: 272, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(onTap: () => _open(it), borderRadius: BorderRadius.circular(14),
        child: ClipRRect(borderRadius: BorderRadius.circular(14), child: AspectRatio(aspectRatio: 16/9,
          child: Stack(fit: StackFit.expand, children: [
            CachedNetworkImage(
              imageUrl: client.imageUrl(it.id, type: 'Backdrop', maxWidth: 640, tag: it.primaryImageTags['Backdrop']),
              fit: BoxFit.cover,
              placeholder: (_, __) => Container(color: AppTheme.surface),
              errorWidget: (_, __, ___) => CachedNetworkImage(
                imageUrl: client.imageUrl(it.id, maxWidth: 400, tag: it.primaryImageTags['Primary']),
                fit: BoxFit.cover, errorWidget: (_, __, ___) => Container(color: AppTheme.surface))),
            Positioned(left: 0, right: 0, bottom: 0, child: LinearProgressIndicator(
              value: it.playedPercentage, minHeight: 3.5,
              backgroundColor: Colors.black45, color: AppTheme.accent2)),
            const Positioned(right: 8, bottom: 8, child: CircleAvatar(radius: 15,
              backgroundColor: Colors.black54, child: Icon(Icons.play_arrow, color: Colors.white, size: 17))),
          ])))),
      const SizedBox(height: 8),
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, color: Colors.white54)),
    ]));
  }
}
