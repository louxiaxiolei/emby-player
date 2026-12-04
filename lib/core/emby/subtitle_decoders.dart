import 'dart:convert';
import 'dart:typed_data';
import 'big5_table.dart';
import 'gbk_table.dart';

/// GBK / Big5 雙位元組解碼 (查表法, 表由編碼標準映射生成)。
/// 用途: 外掛/內嵌原始字幕常是 GBK(簡體) 或 Big5(繁體) 編碼, Dart 內建沒有
/// 這兩個 codec。解碼結果帶品質計分, 呼叫端用分數區分「真解開」與「湊巧對上」。

class LegacyDecode {
  final String text;
  final int unmapped;    // 查無此字的雙位元組數 (會變 U+FFFD)
  final int suspicious;  // 解出擴展區/假名/諺文/私用區等可疑字元數
  final int common;      // 常用漢字 (U+4E00–U+9FFF) 數
  const LegacyDecode(this.text, this.unmapped, this.suspicious, this.common);
  int get bad => unmapped * 3 + suspicious;
}

Uint16List? _gbkTable;
Uint16List? _big5Table;
Uint16List _table(String b64, Uint16List? cache) =>
    cache ?? base64Decode(b64).buffer.asUint16List();

LegacyDecode decodeWithTable(List<int> bytes, Uint16List table) {
  final units = <int>[];
  var unmapped = 0, suspicious = 0, common = 0;
  var i = 0;
  while (i < bytes.length) {
    final b = bytes[i];
    if (b < 0x80) { units.add(b); i++; continue; }
    if (b >= 0x81 && b <= 0xFE && i + 1 < bytes.length) {
      final t = bytes[i + 1];
      if (t >= 0x40 && t <= 0xFE && t != 0x7F) {
        final cp = table[(b - 0x81) * 191 + (t - 0x40)];
        if (cp == 0) { units.add(0xFFFD); unmapped++; }
        else {
          units.add(cp);
          if (cp >= 0x4E00 && cp <= 0x9FFF) { common++; }
          else if ((cp >= 0x3400 && cp <= 0x4DBF) || (cp >= 0x3040 && cp <= 0x30FF) ||
              (cp >= 0xAC00 && cp <= 0xD7AF) || (cp >= 0xE000 && cp <= 0xF8FF)) { suspicious++; }
        }
        i += 2; continue;
      }
    }
    units.add(0xFFFD); unmapped++; i++;
  }
  return LegacyDecode(String.fromCharCodes(units), unmapped, suspicious, common);
}

/// 在 GBK 與 Big5 之間選出可信的解碼; 兩個都不可信時回 null。
/// preferBig5: 字幕標題/語言帶繁體線索 (繁/BIG5/cht) 時優先 Big5。
String? decodeLegacyChinese(List<int> bytes, {bool preferBig5 = false}) {
  _gbkTable ??= _table(gbkTableB64, _gbkTable);
  _big5Table ??= _table(big5TableB64, _big5Table);
  final g = decodeWithTable(bytes, _gbkTable!);
  final b = decodeWithTable(bytes, _big5Table!);
  bool ok(LegacyDecode d) {
    final total = d.common + d.suspicious + d.unmapped;
    return d.common > 0 && d.unmapped <= (total * 0.02).ceil() + 1;
  }
  final gOk = ok(g), bOk = ok(b);
  if (gOk && bOk) {
    if (g.bad != b.bad) return (g.bad < b.bad ? g : b).text;
    return (preferBig5 ? b : g).text;
  }
  if (gOk) return g.text;
  if (bOk) return b.text;
  return null;
}

