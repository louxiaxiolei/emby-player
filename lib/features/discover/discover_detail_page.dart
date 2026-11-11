import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/moviepilot/mp_client.dart';
import '../../core/moviepilot/mp_controller.dart';
import '../../core/moviepilot/mp_models.dart';

/// 發現詳情頁: TMDB 資料 (經 MP) + MoviePilot 訂閱狀態與操作
class DiscoverDetailPage extends StatefulWidget {
  final MpMedia media;
  const DiscoverDetailPage({super.key, required this.media});
  @override State<DiscoverDetailPage> createState() => _DiscoverDetailPageState();
}
class _DiscoverDetailPageState extends State<DiscoverDetailPage> {
  bool _busy = false;
  List<MpPerson> _cast = const [];
  String _overviewText = '';
  MpMedia get m => widget.media;
  @override void initState() {
    super.initState();
    _overviewText = m.overview;
    final mp = context.read<MpController>();
    () async {
      final client = mp.client;
      if (client == null) return;
      var c = await client.creditsFor(m);
      if (c.isEmpty) c = await client.mediaActors(m);
      if (c.isEmpty && m.isDouban) {
        // 豆瓣條目演員鏈 (逐層兜底): 詳情 actors/cast/casts 欄位 → 詳情橋接的 TMDB ID
        // → 片名搜尋橋接 TMDB → 最後解析豆瓣卡片資訊行裡的導演/主演名單 (純文字)
        final detail = await client.mediaDetail(m);
        c = MpClient.parsePeople(detail['actors'] ?? detail['cast'] ?? detail['casts']);
        var tid = (detail['tmdb_id'] as num?)?.toInt() ??
                  (detail['tmdbid'] as num?)?.toInt() ?? 0;
        var detailOv = ((detail['overview'] as String?) ?? '').trim();
        if (c.isEmpty && tid <= 0) {
          final results = await client.searchByTitle(m.title);
          final hits = results.where((r) => r.tmdbId > 0 &&
            (m.year == null || r.year == null || r.year == m.year)).toList();
          final hit = hits.isNotEmpty ? hits.first
            : (results.isNotEmpty ? results.first : null);
          if (hit != null && hit.tmdbId > 0) {
            tid = hit.tmdbId;
            if (detailOv.isEmpty && hit.overview.isNotEmpty) detailOv = hit.overview;
          }
        }
        if (c.isEmpty && tid > 0) c = await client.creditsByTmdbId(tid, m.isTv);
        if (c.isEmpty) c = _castFromMetaLine(m.overview);
        // 豆瓣清單給的「簡介」其實是資訊行 (年/國/類型/導演/主演), 詳情有真簡介就換掉
        if (mounted && detailOv.isNotEmpty) setState(() => _overviewText = detailOv);
      }
      if (mounted && c.isNotEmpty) setState(() => _cast = c);
    }().catchError((_) {});
  }

  /// 豆瓣卡片資訊行格式: 年 / 國家 / 類型 / 導演 / 主演 — 演員鏈全空時的純名單兜底
  List<MpPerson> _castFromMetaLine(String overview) {
    final parts = overview.split(' / ').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (parts.length < 4) return const [];
    final people = <MpPerson>[];
    if (parts.length >= 5) {
      final director = parts[parts.length - 2];
      if (director.length <= 12) people.add(MpPerson(name: director, character: '導演'));
    }
    for (final name in parts.last.split(RegExp(r'\s+'))) {
      if (name.isNotEmpty && name.length <= 12) people.add(MpPerson(name: name));
    }
    return people.take(10).toList();
  }

  Future<void> _subscribe() async {
    final mp = context.read<MpController>();
    int? season;
    if (m.isTv) {
      final seasons = await mp.client!.tvSeasons(m);
      if (!mounted) return;
      if (seasons.length > 1) {
        season = await showDialog<int>(context: context, builder: (ctx) => SimpleDialog(
          title: const Text('訂閱哪一季?'),
          children: seasons.map((s) => SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, s), child: Text('第 $s 季'))).toList()));
        if (season == null) return;
      } else { season = seasons.first; }
    }
    setState(() => _busy = true);
    try {
      final ok = await mp.subscribe(m, season: season);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? '已加入 MoviePilot 訂閱' : '訂閱失敗, 到 MoviePilot 檢查一下')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('訂閱失敗: $e')));
    }
    if (mounted) setState(() => _busy = false);
  }
  Future<void> _unsubscribe(MpSubscription sub) async {
    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('取消訂閱?'),
      content: Text('要取消《${sub.name}》${sub.season != null ? ' 第 ${sub.season} 季' : ''}的訂閱嗎?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('先不要')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('取消訂閱')),
      ]));
    if (yes != true) return;
    setState(() => _busy = true);
    try {
      final ok = await context.read<MpController>().unsubscribe(m.mediaKey, season: sub.season);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? '已取消訂閱' : '取消失敗')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('取消失敗: $e')));
    }
    if (mounted) setState(() => _busy = false);
  }
  String _stateText(String s) => switch (s) {
    'R' => '進行中', 'S' => '已暫停', 'C' => '已完成', _ => s };

  @override Widget build(BuildContext context) {
    final mp = context.watch<MpController>();
    final subs = mp.subsOfMedia(m);
    return Scaffold(backgroundColor: const Color(0xFF0B0E1A),
      body: CustomScrollView(slivers: [
        SliverAppBar(expandedHeight: 240, pinned: true,
          backgroundColor: Colors.transparent,
          flexibleSpace: FlexibleSpaceBar(background: Stack(fit: StackFit.expand, children: [
            if (m.backdropUrl != null) CachedNetworkImage(imageUrl: m.backdropUrl!, httpHeaders: m.backdropHeaders,
              fit: BoxFit.cover, errorWidget: (_, __, ___) => Container(color: Colors.white10))
            else Container(color: Colors.white10),
            const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
              begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [Colors.transparent, Color(0xFF0B0E1A)]))),
          ]))),
        SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.title, style: const TextStyle(fontSize: 25, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text([m.year, m.typeLabel, if (m.voteAverage != null) '★ ${m.voteAverage!.toStringAsFixed(1)}']
              .where((e) => e != null && e.isNotEmpty).join(' · '),
              style: const TextStyle(color: Colors.white60, fontSize: 13.5)),
            if (m.genresText.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(m.genresText, style: const TextStyle(color: Colors.white38, fontSize: 13))],
            const SizedBox(height: 20),
            // 訂閱區
            if (subs.isEmpty)
              SizedBox(width: double.infinity, child: FilledButton.icon(
                onPressed: _busy ? null : _subscribe,
                icon: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.bookmark_add_outlined),
                label: const Text('訂閱 (MoviePilot)'),
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 13))))
            else ...[
              Container(width: double.infinity, padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: Colors.green.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.green.withOpacity(0.4))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Row(children: [
                    Icon(Icons.check_circle, color: Colors.greenAccent, size: 18),
                    SizedBox(width: 6),
                    Text('已在 MoviePilot 訂閱中', style: TextStyle(fontWeight: FontWeight.bold))]),
                  const SizedBox(height: 8),
                  ...subs.map((s) => Row(children: [
                    Expanded(child: Text(
                      '${s.isTv && s.season != null ? '第 ${s.season} 季 · ' : ''}${_stateText(s.state)}',
                      style: const TextStyle(color: Colors.white70, fontSize: 13))),
                    TextButton(onPressed: _busy ? null : () => _unsubscribe(s),
                      child: const Text('取消訂閱', style: TextStyle(color: Colors.redAccent, fontSize: 13))),
                  ])),
                ])),
            ],
            if (_overviewText.isNotEmpty) ...[
              const SizedBox(height: 22),
              const Text('簡介', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(_overviewText, style: const TextStyle(color: Colors.white70, height: 1.65, fontSize: 14)),
            ],
            if (_cast.isNotEmpty) ...[
              const SizedBox(height: 26),
              const Text('演員', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 14),
              SizedBox(height: 152, child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _cast.length,
                separatorBuilder: (_, __) => const SizedBox(width: 18),
                itemBuilder: (_, i) { final p = _cast[i]; return SizedBox(width: 84, child: Column(children: [
                  Container(width: 84, height: 84,
                    decoration: BoxDecoration(shape: BoxShape.circle,
                      color: Colors.white10,
                      boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.45), blurRadius: 10, offset: const Offset(0, 4))]),
                    child: ClipOval(child: p.imageUrl != null
                      ? CachedNetworkImage(imageUrl: p.imageUrl!, httpHeaders: m.headersFor(p.imageUrl), width: 84, height: 84, fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => const Icon(Icons.person, color: Colors.white24, size: 36))
                      : Center(child: Text(p.name.isNotEmpty ? p.name.characters.first : '?',
                          style: const TextStyle(fontSize: 30, color: Colors.white38, fontWeight: FontWeight.w600))))),
                  const SizedBox(height: 8),
                  Text(p.name, maxLines: 2, textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, height: 1.25)),
                  if (p.character.isNotEmpty) Text(p.character, maxLines: 1,
                    textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Colors.white38)),
                ])); })),
            ],
          ]))),
      ]));
  }
}
