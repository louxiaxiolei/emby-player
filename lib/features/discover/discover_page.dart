import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/moviepilot/mp_controller.dart';
import '../../core/moviepilot/mp_models.dart';
import '../../core/theme/app_theme.dart';
import 'discover_detail_page.dart';
import 'discover_more_page.dart';
import 'mp_connect_dialog.dart';

/// 發現頁 (仿 Mark 參考圖): 本週趨勢 / 正在熱映 / 正在播出 三排,
/// 資料由他的 MoviePilot 代理 TMDB; 每張卡即時對照 MP 訂閱 — 已訂閱的掛綠色徽章。
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});
  @override State<DiscoverPage> createState() => _DiscoverPageState();
}
class _DiscoverPageState extends State<DiscoverPage> {
  Future<List<List<MpMedia>>>? _future;
  @override void initState() { super.initState(); _load(); }
  void _load() {
    final mp = context.read<MpController>();
    if (mp.client == null) return;
    _future = Future.wait([
      mp.client!.recommendList('trending', 1),
      mp.client!.recommendList('tmdbMovies', 1),
      mp.client!.recommendList('tmdbTvs', 1),
      mp.client!.recommendList('doubanMovies', 1),
      mp.client!.recommendList('doubanTvs', 1),
    ]);
    mp.refreshSubscriptions();
  }
  Future<void> _refresh() async {
    _load();
    try { await _future; } catch (_) {}
    if (mounted) setState(() {});
  }
  @override Widget build(BuildContext context) {
    final mp = context.watch<MpController>();
    if (!mp.connected) {
      return Scaffold(appBar: AppBar(title: const Text('發現')),
        body: Center(child: Padding(padding: const EdgeInsets.all(32), child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.explore_outlined, size: 56, color: Colors.white24),
            const SizedBox(height: 16),
            const Text('連結 MoviePilot 後, 這裡會顯示本週趨勢、正在熱映、正在播出,\n並即時標出你已經訂閱了哪些。',
              textAlign: TextAlign.center, style: TextStyle(color: Colors.white60, height: 1.6)),
            const SizedBox(height: 20),
            FilledButton.icon(onPressed: () => showMpConnectDialog(context),
              icon: const Icon(Icons.link), label: const Text('連結 MoviePilot')),
          ]))));
    }
    return Scaffold(
      appBar: AppBar(title: const Text('發現'), actions: [
        Center(child: Text(mp.loadingSubs ? '訂閱同步中…'
            : mp.subsError != null ? '訂閱同步失敗'
            : '已訂閱 ${mp.subscriptions.length} 部',
          style: const TextStyle(color: Colors.white54, fontSize: 12.5))),
        IconButton(icon: const Icon(Icons.refresh), tooltip: '重新整理', onPressed: _refresh),
      ]),
      body: RefreshIndicator(onRefresh: _refresh, child: FutureBuilder<List<List<MpMedia>>>(
        future: _future,
        builder: (ctx, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return ListView(children: [Padding(padding: const EdgeInsets.all(32),
              child: Text('載入失敗: ${snap.error}\n下拉重試', textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white54, height: 1.6)))]);
          }
          final data = snap.data!;
          return ListView(children: [
            if (data[0].isNotEmpty) _shelf('本週趨勢', 'trending', data[0].take(12).map((m) =>
              _wideCard(m, mp.isSubscribed(m))).toList(), height: 168),
            if (data[1].isNotEmpty) _shelf('TMDB 熱門電影', 'tmdbMovies', data[1].take(15).map((m) =>
              _posterCard(m, mp.isSubscribed(m))).toList(), height: 205),
            if (data[2].isNotEmpty) _shelf('TMDB 熱門劇集', 'tmdbTvs', data[2].take(15).map((m) =>
              _posterCard(m, mp.isSubscribed(m))).toList(), height: 205),
            if (data[3].isNotEmpty) _shelf('豆瓣熱門電影', 'doubanMovies', data[3].take(15).map((m) =>
              _posterCard(m, mp.isSubscribed(m))).toList(), height: 205),
            if (data[4].isNotEmpty) _shelf('豆瓣熱門電視', 'doubanTvs', data[4].take(15).map((m) =>
              _posterCard(m, mp.isSubscribed(m))).toList(), height: 205),
            const SizedBox(height: 24),
          ]);
        })));
  }
  Widget _shelf(String title, String source, List<Widget> children, {required double height}) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 14, 8, 10), child: Row(children: [
        Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const Spacer(),
        TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => DiscoverMorePage(source: source, title: title))),
          child: const Row(mainAxisSize: MainAxisSize.min, children: [
            Text('更多', style: TextStyle(color: Colors.white54, fontSize: 13)),
            Icon(Icons.chevron_right, size: 17, color: Colors.white54),
          ])),
      ])),
      SizedBox(height: height, child: ListView.separated(scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: children.length, separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, i) => children[i])),
    ]);
  Widget _badge() => Container(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(color: Colors.green.shade600, borderRadius: BorderRadius.circular(9)),
    child: const Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.check, size: 11, color: Colors.white),
      SizedBox(width: 2),
      Text('已訂閱', style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.bold))]));
  void _open(MpMedia m) => Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => DiscoverDetailPage(media: m)));
  Widget _posterCard(MpMedia m, bool subscribed) => SizedBox(width: 120, child: Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(onTap: () => _open(m), borderRadius: AppTheme.posterRadius,
        child: ClipRRect(borderRadius: AppTheme.posterRadius, child: AspectRatio(aspectRatio: 2/3,
          child: Stack(fit: StackFit.expand, children: [
            if (m.posterUrl != null) CachedNetworkImage(imageUrl: m.posterUrl!, httpHeaders: m.posterHeaders, fit: BoxFit.cover,
              placeholder: (_, __) => Container(color: AppTheme.surface),
              errorWidget: (_, __, ___) => Container(color: AppTheme.surface,
                child: const Icon(Icons.movie_outlined, size: 40, color: Colors.white24)))
            else Container(color: AppTheme.surface,
              child: const Icon(Icons.movie_outlined, size: 40, color: Colors.white24)),
            if (subscribed) Positioned(top: 6, right: 6, child: _badge()),
          ])))),
      const SizedBox(height: 6),
      Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
      if (m.year != null) Text(m.year!, style: const TextStyle(fontSize: 11, color: Colors.white54)),
    ]));
  Widget _wideCard(MpMedia m, bool subscribed) => SizedBox(width: 248, child: Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(onTap: () => _open(m), borderRadius: AppTheme.posterRadius,
        child: ClipRRect(borderRadius: AppTheme.posterRadius, child: AspectRatio(aspectRatio: 16/9,
          child: Stack(fit: StackFit.expand, children: [
            if (m.backdropUrl != null) CachedNetworkImage(imageUrl: m.backdropUrl!, httpHeaders: m.backdropHeaders, fit: BoxFit.cover,
              placeholder: (_, __) => Container(color: AppTheme.surface),
              errorWidget: (_, __, ___) => Container(color: AppTheme.surface,
                child: const Icon(Icons.movie_outlined, size: 40, color: Colors.white24)))
            else Container(color: AppTheme.surface,
              child: const Icon(Icons.movie_outlined, size: 40, color: Colors.white24)),
            if (m.voteAverage != null) Positioned(left: 6, bottom: 6, child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
              child: Text('★ ${m.voteAverage!.toStringAsFixed(1)}',
                style: const TextStyle(color: Colors.amber, fontSize: 11)))),
            if (subscribed) Positioned(top: 6, right: 6, child: _badge()),
          ])))),
      const SizedBox(height: 6),
      Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
      Text([m.year, m.genresText].where((e) => e != null && e.isNotEmpty).join(' · '),
        maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11.5, color: Colors.white54)),
    ]));
}
