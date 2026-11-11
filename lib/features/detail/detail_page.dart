import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/emby/emby_models.dart';
import '../../core/emby/playback_resolver.dart';
import '../../core/theme/app_theme.dart';
import '../player/player_page.dart';
import '../settings/account_controller.dart';

/// 詳情頁 (v3, 仿主流播放器詳情版式):
/// 全幅背圖背景 → 置中 Logo/片名 → 資訊行 (日期·地區·片長)
/// → 白色播放丸 (含續播時間) + 收藏/已看膠囊工具列
/// → 簡介 (可展開) → 評分行 → 播放資源卡 → 劇集 → 演員 → 詳細資訊
class DetailPage extends StatefulWidget {
  final EmbyItem item; const DetailPage({super.key, required this.item});
  @override State<DetailPage> createState() => _DetailPageState();
}
class _DetailPageState extends State<DetailPage> {
  late EmbyItem _item;
  List<EmbyItem> _episodes = [];
  MediaSourceInfo? _source;
  bool _overviewExpanded = false;
  bool _mediaExpanded = true; // 媒體資訊卡片組展開/收起 (仿參考版式)
  late bool _fav;
  late bool _playedFlag;

  @override void initState() { super.initState();
    _item = widget.item;
    _fav = widget.item.isFavorite;
    _playedFlag = widget.item.played;
    // 進詳情頁就預取 PlaybackInfo — 按下播放時幾乎零等待
    PlaybackResolver(context.read<AccountController>().active!).prefetch(widget.item.id);
    _loadDetail();
    if (widget.item.type == 'Series') _loadEpisodes();
  }
  Future<void> _loadDetail() async {
    final client = context.read<AccountController>().client!;
    try {
      final full = await client.getItemDetail(widget.item.id);
      if (mounted) setState(() { _item = full; _fav = full.isFavorite; _playedFlag = full.played; });
    } catch (_) {}
    if (widget.item.type != 'Series') {
      final src = await client.getMediaSourceInfo(widget.item.id);
      if (mounted) setState(() => _source = src);
    }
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

  Future<void> _toggleFav() async {
    final client = context.read<AccountController>().client!;
    final next = !_fav;
    setState(() => _fav = next);
    try { await client.setFavorite(_item.id, next); }
    catch (_) { if (mounted) setState(() => _fav = !next); }
  }
  Future<void> _togglePlayed() async {
    final client = context.read<AccountController>().client!;
    final next = !_playedFlag;
    setState(() => _playedFlag = next);
    try { await client.setPlayed(_item.id, next); }
    catch (_) { if (mounted) setState(() => _playedFlag = !next); }
  }

  // ---- 下載原片 (原始檔案, 畫質與伺服器上的檔案完全一致) ----
  bool _downloadBusy = false;
  String _sanitizeFileName(String name) =>
      name.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').trim();

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 5)));
  }

  Future<void> _downloadOriginal() async {
    if (_downloadBusy) return;
    final client = context.read<AccountController>().client!;
    final it = _item;
    var src = _source;
    src ??= await client.getMediaSourceInfo(it.id);
    if (!mounted) return;
    if (src == null) { _snack('讀不到原始檔案資訊, 無法下載'); return; }
    final info = src;
    final ext = info.container.isEmpty ? 'mkv' : info.container.toLowerCase();
    final fileName = '${_sanitizeFileName(it.name)}.$ext';
    final photoCompatible = ['mp4', 'mov', 'm4v'].contains(ext);
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('下載原片'),
      content: Text('$fileName\n大小: ${info.sizeText.isEmpty ? '未知' : info.sizeText}\n\n'
        '${photoCompatible ? '此格式可直接存入相簿。' : '此格式相簿不收, 下載完成後會跳出分享選單, 選「儲存到檔案」即可。'}\n'
        '這是伺服器上的原始檔案, 畫質與原片完全一致。'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('開始下載')),
      ])) ?? false;
    if (!confirmed || !mounted) return;

    setState(() => _downloadBusy = true);
    final cancelToken = CancelToken();
    final progress = ValueNotifier<(int, int)>((0, info.sizeBytes ?? -1));
    var dialogOpen = true;
    showDialog<void>(context: context, barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('正在下載原片'),
        content: ValueListenableBuilder<(int, int)>(valueListenable: progress, builder: (_, v, __) {
          final total = v.$2, received = v.$1;
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            LinearProgressIndicator(value: total > 0 ? received / total : null),
            const SizedBox(height: 10),
            Text(total > 0
              ? '${(received / total * 100).toStringAsFixed(1)}% · ${(received / 1000000000).toStringAsFixed(2)} / ${(total / 1000000000).toStringAsFixed(2)} GB'
              : '已下載 ${(received / 1000000).toStringAsFixed(0)} MB'),
          ]);
        }),
        actions: [TextButton(onPressed: () => cancelToken.cancel(), child: const Text('取消下載'))],
      )).whenComplete(() => dialogOpen = false);
    void closeDialog() { if (dialogOpen && mounted) Navigator.of(context).pop(); }
    try {
      final dir = await getTemporaryDirectory();
      final savePath = '${dir.path}/$fileName';
      await client.downloadOriginal(it.id, savePath,
        cancelToken: cancelToken,
        onProgress: (r, t) => progress.value = (r, t));
      closeDialog();
      if (!mounted) return;
      if (photoCompatible) {
        try { await Gal.requestAccess(toAlbum: true); } catch (_) {}
        await Gal.putVideo(savePath, album: 'Tobey Player');
        try { await File(savePath).delete(); } catch (_) {}
        _snack('原片已存入相簿 (Tobey Player 相簿)');
      } else {
        await Share.shareXFiles([XFile(savePath)], subject: fileName);
        _snack('下載完成: $fileName');
      }
    } on DioException catch (e) {
      closeDialog();
      _snack(e.type == DioExceptionType.cancel ? '下載已取消' : '下載失敗: ${e.message ?? e.type}');
    } catch (e) {
      closeDialog();
      _snack('處理失敗: $e');
    } finally {
      if (mounted) setState(() => _downloadBusy = false);
    }
  }

  String _fmtRuntime(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60;
    return h > 0 ? '$h 小時 $m 分鐘' : '$m 分鐘';
  }
  String _fmtClock(Duration d) {
    final h = d.inHours;
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
  String _metaLine(EmbyItem it) {
    final parts = <String>[];
    final pd = it.premiereDate;
    if (pd != null) parts.add('${pd.year} 年 ${pd.month} 月 ${pd.day} 日');
    else if (it.productionYear != null) parts.add('${it.productionYear} 年');
    if (it.productionLocations.isNotEmpty) parts.add(it.productionLocations.join('/'));
    if (it.runtime != null) parts.add(_fmtRuntime(it.runtime!));
    return parts.join(' · ');
  }

  @override Widget build(BuildContext context) {
    final client = context.read<AccountController>().client!;
    final account = context.read<AccountController>().active!;
    final it = _item;
    final isSeries = it.type == 'Series';
    final playTarget = isSeries ? (_episodes.isNotEmpty ? _episodes.first : null) : it;
    final meta = _metaLine(it);
    return Scaffold(backgroundColor: AppTheme.bg, body: Stack(children: [
      // ---- 全幅背圖背景 + 漸層罩 ----
      Positioned.fill(child: CachedNetworkImage(
        imageUrl: client.imageUrl(it.id, type: 'Backdrop', maxWidth: 1280),
        fit: BoxFit.cover, alignment: Alignment.topCenter,
        errorWidget: (_, __, ___) => CachedNetworkImage(
          imageUrl: client.imageUrl(it.id, maxWidth: 800),
          fit: BoxFit.cover, alignment: Alignment.topCenter,
          errorWidget: (_, __, ___) => Container(color: AppTheme.surface)))),
      const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        stops: [0.0, 0.42, 0.72, 1.0],
        colors: [Color(0x59000000), Color(0xA60B0B10), Color(0xE60B0B10), AppTheme.bg])))),
      // ---- 內容 ----
      SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // 頂欄: 圓形返回鍵
        SafeArea(bottom: false, child: Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(children: [
            Material(color: Colors.black38, shape: const CircleBorder(),
              child: IconButton(icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white, size: 19),
                onPressed: () => Navigator.of(context).pop())),
          ]))),
        const SizedBox(height: 64),
        // Logo / 片名 (置中)
        Padding(padding: const EdgeInsets.symmetric(horizontal: 28), child: Center(child:
          it.hasLogo
            ? CachedNetworkImage(
                imageUrl: client.imageUrl(it.id, type: 'Logo', maxWidth: 900, tag: it.primaryImageTags['Logo']),
                height: 92, fit: BoxFit.contain,
                placeholder: (_, __) => const SizedBox(height: 92),
                errorWidget: (_, __, ___) => _bigTitle(it))
            : _bigTitle(it))),
        const SizedBox(height: 16),
        // 資訊行 (置中)
        if (meta.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(meta, textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 13.5))),
        const SizedBox(height: 20),
        // 播放列: 白色播放丸 + 工具膠囊
        if (playTarget != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Expanded(child: Material(color: Colors.white, borderRadius: BorderRadius.circular(28),
              child: InkWell(borderRadius: BorderRadius.circular(28), onTap: () => _play(playTarget),
                child: SizedBox(height: 54, child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  const Icon(Icons.play_arrow, color: Colors.black, size: 26),
                  const SizedBox(width: 6),
                  Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(isSeries ? '播放第一集' : (it.resumePosition > Duration.zero ? '繼續播放' : '播放'),
                      style: const TextStyle(color: Colors.black, fontSize: 15.5, fontWeight: FontWeight.bold, height: 1.1)),
                    if (!isSeries && it.resumePosition > Duration.zero)
                      Text(_fmtClock(it.resumePosition),
                        style: const TextStyle(color: Colors.black54, fontSize: 11.5, height: 1.1)),
                  ]),
                ]))))),
            const SizedBox(width: 10),
            Container(height: 54, decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.14), borderRadius: BorderRadius.circular(28),
              border: Border.all(color: Colors.white24)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(tooltip: '收藏', onPressed: _toggleFav,
                  icon: Icon(_fav ? Icons.favorite : Icons.favorite_border,
                    color: _fav ? Colors.redAccent : Colors.white, size: 22)),
                IconButton(tooltip: '標記已看', onPressed: _togglePlayed,
                  icon: Icon(_playedFlag ? Icons.check_circle : Icons.check_circle_outline,
                    color: _playedFlag ? Colors.greenAccent : Colors.white, size: 22)),
                if (it.type != 'Series') IconButton(tooltip: '下載原片',
                  onPressed: _downloadBusy ? null : _downloadOriginal,
                  icon: const Icon(Icons.download_rounded, color: Colors.white, size: 22)),
              ])),
          ])),
        // 續播進度
        if (!isSeries && it.playedPercentage > 0) Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
            value: it.playedPercentage, minHeight: 4,
            backgroundColor: Colors.white12, color: Colors.white))),
        // 簡介 (可展開)
        if (it.overview != null && it.overview!.isNotEmpty) Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(it.overview!, maxLines: _overviewExpanded ? null : 4,
              overflow: _overviewExpanded ? TextOverflow.visible : TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 14, height: 1.6)),
            if (it.overview!.length > 120) GestureDetector(
              onTap: () => setState(() => _overviewExpanded = !_overviewExpanded),
              child: Padding(padding: const EdgeInsets.only(top: 6),
                child: Text(_overviewExpanded ? '收起' : '展開全部',
                  style: const TextStyle(color: AppTheme.accent2, fontSize: 13)))),
          ])),
        // 評分行 (置中)
        if (it.communityRating != null || it.criticRating != null || it.officialRating != null)
          Padding(padding: const EdgeInsets.only(top: 16), child: Wrap(
            alignment: WrapAlignment.center, spacing: 14, children: [
              if (it.communityRating != null) _ratingChip('★', it.communityRating!.toStringAsFixed(1), Colors.amber),
              if (it.criticRating != null) _ratingChip('評論家', '${it.criticRating!.round()}%', Colors.greenAccent),
              if (it.officialRating != null) Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(border: Border.all(color: Colors.white54), borderRadius: BorderRadius.circular(4)),
                child: Text(it.officialRating!, style: const TextStyle(color: Colors.white70, fontSize: 12))),
            ])),
        // 播放資源
        if (_source != null) ...[
          Padding(padding: const EdgeInsets.fromLTRB(16, 26, 16, 0), child: Row(children: [
            const Text('播放資源：', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold)),
            Container(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              child: Text(_source!.qualityLabel,
                style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 13))),
          ])),
          // 摘要卡 (仿參考): SDR/畫質 + 大小/碼率 + 伺服器 (可直接播放)
          Container(margin: const EdgeInsets.fromLTRB(16, 12, 16, 0), padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: Colors.white.withOpacity(0.10), borderRadius: BorderRadius.circular(20)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text(_source!.videoRange, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                const SizedBox(width: 10),
                if (_source!.container.isNotEmpty) Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(border: Border.all(color: Colors.white38),
                    borderRadius: BorderRadius.circular(6)),
                  child: Text(_source!.container.toUpperCase(),
                    style: const TextStyle(color: Colors.white70, fontSize: 11.5))),
                const Spacer(),
                const Icon(Icons.check_circle, size: 18, color: Colors.greenAccent),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                if (_source!.sizeText.isNotEmpty) ...[
                  const Icon(Icons.storage_outlined, size: 15, color: Colors.white60),
                  const SizedBox(width: 4),
                  Text(_source!.sizeText, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                  const SizedBox(width: 18)],
                if (_source!.bitrateText.isNotEmpty) ...[
                  const Icon(Icons.speed_outlined, size: 15, color: Colors.white60),
                  const SizedBox(width: 4),
                  Text(_source!.bitrateText, style: const TextStyle(color: Colors.white70, fontSize: 13))],
              ]),
              const SizedBox(height: 10),
              Row(children: [
                const Icon(Icons.play_circle_fill, size: 17, color: Colors.greenAccent),
                const SizedBox(width: 6),
                Expanded(child: Text(account.serverName.isNotEmpty ? account.serverName : account.serverUrl,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5))),
                const Text('可直接播放', style: TextStyle(color: Colors.white38, fontSize: 12)),
              ]),
            ])),
          // 展開/收起切換
          InkWell(onTap: () => setState(() => _mediaExpanded = !_mediaExpanded),
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(_mediaExpanded ? Icons.expand_less : Icons.expand_more, size: 19, color: Colors.white60),
                const SizedBox(width: 4),
                Text(_mediaExpanded ? '收起' : '展開媒體資訊',
                  style: const TextStyle(color: Colors.white60, fontSize: 13.5)),
              ]))),
          // 卡片組: 影片 / 音頻 (每軌一張) / 字幕 (全部一張) — 橫滑
          if (_mediaExpanded && _source!.streams.isNotEmpty)
            SizedBox(height: 348, child: ListView(scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: _streamCards())),
          if (_item.dateCreated != null)
            Padding(padding: const EdgeInsets.only(top: 14), child: Center(child: Text(
              '加入日期  ${_item.dateCreated!.year}年${_item.dateCreated!.month}月${_item.dateCreated!.day}日 '
              '${_item.dateCreated!.hour.toString().padLeft(2, '0')}:${_item.dateCreated!.minute.toString().padLeft(2, '0')}',
              style: const TextStyle(color: Colors.white38, fontSize: 12.5)))),
        ],
        // 劇集
        if (_episodes.isNotEmpty) ...[
          const Padding(padding: EdgeInsets.fromLTRB(16, 26, 16, 10),
            child: Text('劇集', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold))),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Column(children:
            _episodes.map((ep) => _EpisodeCard(
              episode: ep,
              thumbUrl: client.imageUrl(ep.id, maxWidth: 480, tag: ep.primaryImageTags['Primary']),
              onTap: () => _play(ep))).toList())),
        ],
        // 演員陣容
        if (it.people.isNotEmpty) ...[
          const Padding(padding: EdgeInsets.fromLTRB(16, 26, 16, 10),
            child: Text('演員陣容', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold))),
          SizedBox(height: 118, child: ListView.separated(
            scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: it.people.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (_, i) { final p = it.people[i]; return SizedBox(width: 68, child: Column(children: [
              CircleAvatar(radius: 32, backgroundColor: AppTheme.surface,
                child: ClipOval(child: CachedNetworkImage(
                  imageUrl: client.imageUrl(p.id, maxWidth: 200, tag: p.imageTag),
                  width: 64, height: 64, fit: BoxFit.cover,
                  errorWidget: (_, __, ___) => const Icon(Icons.person, color: Colors.white24, size: 30)))),
              const SizedBox(height: 6),
              Text(p.name, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, height: 1.15)),
              Text(p.type == 'Director' ? '導演' : (p.role ?? ''),
                maxLines: 1, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: Colors.white38)),
            ])); })),
        ],
        // 詳細資訊
        const Padding(padding: EdgeInsets.fromLTRB(16, 26, 16, 6),
          child: Text('詳細資訊', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Column(children: [
          if (it.genres.isNotEmpty) _InfoRow('類型', it.genres.join('、')),
          _InfoRow('類別', _typeLabel(it.type)),
          if (it.productionYear != null) _InfoRow('上映年份', '${it.productionYear}'),
          if (it.runtime != null) _InfoRow('片長', _fmtRuntime(it.runtime!)),
          if (it.communityRating != null) _InfoRow('評分', it.communityRating!.toStringAsFixed(1)),
          _InfoRow('狀態', _playedFlag ? '已看完' : '未看完'),
        ])),
        const SizedBox(height: 44),
      ])),
    ]));
  }

  Widget _cardRow(String label, String? value) {
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.symmetric(vertical: 4.5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 78, child: Text('$label：',
          style: const TextStyle(color: Colors.white38, fontSize: 13))),
        Expanded(child: Text(value, style: const TextStyle(color: Colors.white, fontSize: 13))),
      ]));
  }
  Widget _streamCard(IconData icon, String title, List<Widget> rows) => Container(
    width: 292, margin: const EdgeInsets.only(right: 12), padding: const EdgeInsets.all(15),
    decoration: BoxDecoration(color: Colors.white.withOpacity(0.08), borderRadius: BorderRadius.circular(18)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [Icon(icon, size: 18, color: Colors.white),
        const SizedBox(width: 7),
        Text(title, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold))]),
      const SizedBox(height: 10),
      Expanded(child: SingleChildScrollView(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: rows))),
    ]));
  List<Widget> _streamCards() {
    final streams = _source!.streams;
    final cards = <Widget>[];
    final videos = streams.where((s) => s.type == 'Video').toList();
    if (videos.isNotEmpty) {
      final v = videos.first;
      cards.add(_streamCard(Icons.movie_outlined, '影片', [
        _cardRow('標題', v.displayTitle),
        _cardRow('解析度', (v.width != null && v.height != null) ? '${v.width}×${v.height}' : null),
        _cardRow('色彩範圍', v.videoRange),
        _cardRow('文件大小', _source!.sizeText),
        _cardRow('碼率', v.bitRateText.isNotEmpty ? v.bitRateText : _source!.bitrateText),
        _cardRow('幀率', v.frameRate?.toStringAsFixed(1)),
        _cardRow('編碼', v.codec),
        _cardRow('配置', v.profile),
        _cardRow('基色', v.colorPrimaries),
        _cardRow('色彩空間', v.colorSpace),
        _cardRow('深度', v.bitDepth == null ? null : '${v.bitDepth}'),
      ]));
    }
    for (final a in streams.where((s) => s.type == 'Audio')) {
      cards.add(_streamCard(Icons.music_note_outlined, '音頻', [
        _cardRow('子標題', a.displayTitle),
        _cardRow('語言', a.language),
        _cardRow('編碼', a.codec),
        _cardRow('聲道數', a.channels == null ? null : '${a.channels}'),
        _cardRow('聲道佈局', a.channelLayout),
        _cardRow('採樣率', a.sampleRate == null ? null : '${a.sampleRate}'),
        _cardRow('碼率', a.bitRateText),
      ]));
    }
    final subs = streams.where((s) => s.type == 'Subtitle').toList();
    if (subs.isNotEmpty) {
      final rows = <Widget>[];
      for (var i = 0; i < subs.length; i++) {
        final s = subs[i];
        if (i > 0) rows.add(const Padding(padding: EdgeInsets.symmetric(vertical: 7),
          child: Divider(color: Colors.white12, height: 1)));
        rows.addAll([
          _cardRow('標題', s.title),
          _cardRow('子標題', s.displayTitle),
          _cardRow('語言', s.language),
          _cardRow('編碼', s.codec),
        ]);
      }
      cards.add(_streamCard(Icons.subtitles_outlined, '字幕', rows));
    }
    return cards;
  }
  Widget _infoRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3.5),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: 52, child: Text(label,
        style: const TextStyle(color: Colors.white38, fontSize: 13))),
      Expanded(child: Text(value, style: const TextStyle(color: Colors.white, fontSize: 13.5))),
    ]));
  Widget _bigTitle(EmbyItem it) => Text(it.name, textAlign: TextAlign.center,
    style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold, height: 1.2,
      shadows: [Shadow(color: Colors.black87, blurRadius: 12)]));

  Widget _ratingChip(String label, String value, Color color) => Row(mainAxisSize: MainAxisSize.min, children: [
    Text(label, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.bold)),
    const SizedBox(width: 4),
    Text(value, style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w600)),
  ]);

  String _typeLabel(String type) => switch (type) {
    'Movie' => '電影', 'Series' => '劇集', 'Episode' => '單集', _ => type };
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
    color: Colors.white.withOpacity(0.07), clipBehavior: Clip.antiAlias,
    child: InkWell(onTap: onTap, child: Row(children: [
      SizedBox(width: 128, child: AspectRatio(aspectRatio: 16 / 9, child: Stack(fit: StackFit.expand, children: [
        CachedNetworkImage(imageUrl: thumbUrl, fit: BoxFit.cover,
          errorWidget: (_, __, ___) => Container(color: AppTheme.surface)),
        const Center(child: Icon(Icons.play_circle_fill, color: Colors.white70, size: 30)),
        if (episode.playedPercentage > 0) Positioned(left: 0, right: 0, bottom: 0,
          child: LinearProgressIndicator(value: episode.playedPercentage, minHeight: 3,
            backgroundColor: Colors.black45, color: Colors.white)),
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
