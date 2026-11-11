/// 輕量字幕解析引擎 — 把 Emby 下載回來的字幕原文解析成時間軸,
/// 由播放頁用播放位置自己查表上屏 (不經過 mpv/libass 的字幕渲染,
/// v1.0.6/v1.0.7 兩種 mpv 路徑在真機上都選了不顯示, 改走完全自控路徑)。
/// 支援: SRT / WebVTT (時間軸文字), ASS/SSA (只取 Dialogue 文字, 去除特效標籤)。
class SubCue {
  final Duration start;
  final Duration end;
  final String text;
  const SubCue(this.start, this.end, this.text);
}

List<SubCue> parseSubtitles(String raw) {
  final t = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (t.contains('[Script Info]') || t.contains('Dialogue:')) return _parseAss(t);
  return _parseSrtVtt(t);
}

/// 在已排序的 cues 中找 pos 當下應顯示的文字 (二分搜尋最後一條 start<=pos, 再驗 end)
String cueTextAt(List<SubCue> cues, Duration pos) {
  if (cues.isEmpty) return '';
  var lo = 0, hi = cues.length - 1, ans = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (cues[mid].start <= pos) { ans = mid; lo = mid + 1; } else { hi = mid - 1; }
  }
  if (ans < 0) return '';
  final c = cues[ans];
  return pos <= c.end ? c.text : '';
}

Duration? _ts(String s) {
  // 00:01:23,456 / 00:01:23.456 / 01:23.456 (VTT 可省小時)
  final m = RegExp(r'(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})').firstMatch(s.trim());
  if (m == null) return null;
  final h = int.parse(m.group(1) ?? '0');
  final min = int.parse(m.group(2)!);
  final sec = int.parse(m.group(3)!);
  var ms = int.parse(m.group(4)!);
  if (m.group(4)!.length == 1) ms *= 100;
  if (m.group(4)!.length == 2) ms *= 10;
  return Duration(hours: h, minutes: min, seconds: sec, milliseconds: ms);
}

String _cleanText(String s) => s
  .replaceAll(RegExp(r'\{[^}]*\}'), '')            // ASS override 標籤 / SRT 定位標籤
  .replaceAll(RegExp(r'<[^>]+>'), '')               // HTML 標籤 (保留文字)
  .replaceAll('&nbsp;', ' ')
  .replaceAll('&amp;', '&')
  .replaceAll('&lt;', '<')
  .replaceAll('&gt;', '>')
  .trim();

List<SubCue> _parseSrtVtt(String t) {
  final cues = <SubCue>[];
  for (final block in t.split(RegExp(r'\n\s*\n'))) {
    final lines = block.split('\n').where((l) => l.trim().isNotEmpty).toList();
    final ti = lines.indexWhere((l) => l.contains('-->'));
    if (ti < 0) continue;
    // VTT 的 NOTE / STYLE 區塊沒有時間軸會被上面的 indexWhere 擋掉
    final parts = lines[ti].split('-->');
    if (parts.length < 2) continue;
    final start = _ts(parts[0]);
    final end = _ts(parts[1].trim().split(RegExp(r'\s+')).first); // 去掉 VTT cue settings
    if (start == null || end == null) continue;
    final text = _cleanText(lines.sublist(ti + 1).join('\n'));
    if (text.isNotEmpty) cues.add(SubCue(start, end, text));
  }
  cues.sort((a, b) => a.start.compareTo(b.start));
  return cues;
}

List<SubCue> _parseAss(String t) {
  final cues = <SubCue>[];
  var startIdx = 1, endIdx = 2, textIdx = 9; // ASS 預設 Format 順序
  for (final line in t.split('\n')) {
    final l = line.trim();
    if (l.startsWith('Format:')) {
      final fields = l.substring(7).split(',').map((e) => e.trim().toLowerCase()).toList();
      final si = fields.indexOf('start'), ei = fields.indexOf('end'), ti = fields.indexOf('text');
      if (si >= 0) startIdx = si;
      if (ei >= 0) endIdx = ei;
      if (ti >= 0) textIdx = ti;
    } else if (l.startsWith('Dialogue:')) {
      final body = l.substring(9).trim();
      // Text 是最後一個欄位且可含逗號: 只切出 textIdx 個逗號之前的部分
      final parts = <String>[];
      var rest = body;
      for (var i = 0; i < textIdx; i++) {
        final c = rest.indexOf(',');
        if (c < 0) { rest = ''; break; }
        parts.add(rest.substring(0, c));
        rest = rest.substring(c + 1);
      }
      if (parts.length <= endIdx) continue;
      // ASS 時間 H:MM:SS.cc (厘秒 2 位) — _ts 的小數位數換算會處理
      final start = _ts(parts[startIdx]);
      final end = _ts(parts[endIdx]);
      if (start == null || end == null) continue;
      final text = _cleanText(rest.replaceAll(r'\N', '\n').replaceAll(r'\n', '\n'));
      if (text.isNotEmpty) cues.add(SubCue(start, end, text));
    }
  }
  cues.sort((a, b) => a.start.compareTo(b.start));
  return cues;
}
