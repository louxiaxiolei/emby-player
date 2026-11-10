import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../core/emby/emby_models.dart';
import '../core/theme/app_theme.dart';

class PosterCard extends StatelessWidget {
  final EmbyItem item; final String imageUrl; final VoidCallback onTap; final VoidCallback? onFocus;
  final double width;
  const PosterCard({super.key, required this.item, required this.imageUrl, required this.onTap, this.onFocus, this.width = 120});
  @override Widget build(BuildContext context) => SizedBox(width: width, child: Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(onTap: onTap, borderRadius: AppTheme.posterRadius, child: MouseRegion(
        onEnter: (_) => onFocus?.call(), // 滑鼠/觸碰預取 PlaybackInfo, 加速起播
        child: ClipRRect(borderRadius: AppTheme.posterRadius, child: AspectRatio(aspectRatio: 2/3,
          child: Stack(fit: StackFit.expand, children: [
            CachedNetworkImage(imageUrl: imageUrl, fit: BoxFit.cover,
              placeholder: (_, __) => Container(color: AppTheme.surface),
              errorWidget: (_, __, ___) => Container(color: AppTheme.surface,
                child: const Icon(Icons.movie_outlined, size: 40, color: Colors.white24))),
            if (item.playedPercentage > 0) Positioned(left: 0, right: 0, bottom: 0,
              child: LinearProgressIndicator(value: item.playedPercentage, minHeight: 3,
                backgroundColor: Colors.black45, color: AppTheme.accent2)),
          ]))))),
      const SizedBox(height: 6),
      Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
      if (item.productionYear != null) Text('${item.productionYear}',
        style: const TextStyle(fontSize: 11, color: Colors.white54)),
    ]));
}

class MediaShelf extends StatelessWidget {
  final String title; final List<Widget> children;
  const MediaShelf({super.key, required this.title, required this.children});
  @override Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Padding(padding: const EdgeInsets.fromLTRB(16, 20, 16, 10),
      child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
    SizedBox(height: 205, child: ListView.separated(scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: children.length, separatorBuilder: (_, __) => const SizedBox(width: 12),
      itemBuilder: (_, i) => children[i])),
  ]);
}
