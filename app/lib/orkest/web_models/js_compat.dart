// web 模型移植用的 JavaScript 语义垫片（无对应 TS 源文件；Orkest F044 T033 / T034 / T035 / T038 / T044）。
//
// lib/web_models/ 下的函数逐行移植自 Orkest web 客户端（packages/core-ui/src/client/…，移植自 Orkest commit 50607004），
// 由 test/web_models/ 对 test/orkest/fixtures/web/*.json 逐例比对。web 侧依赖的几处 JS 内建语义与 Dart 不同，统一收在这里：
//
// - 时区：web 用浏览器本地时区（夹具生成时钉在 `Asia/Shanghai`）。Asia/Shanghai 自 1991 年起无夏令时，恒为 UTC+8，
//   这里直接按固定偏移换算（不引时区库，不读设备时区）；调用方要按设备时区显示时可传 `utcOffset: DateTime.now().timeZoneOffset`
//   （固定偏移，不处理跨夏令时切换）。
// - `Math.round`：半数向 +∞ 取整（Dart 的 `round()` 向远离零取整，负数半数时不同）。
// - `String(number)`：整数值的 double 不带 `.0`。
// - `Date.parse`：解析失败为 NaN（这里为 null）；不带时区的「日期 + 时刻」按本地时区、只有日期按 UTC（ECMAScript 规定）。
// - `Date#toISOString`：`YYYY-MM-DDTHH:mm:ss.sssZ`。
// - `Array#sort`：稳定排序（Dart 的 `List.sort` 不保证稳定）。
// - `String#localeCompare`：ICU 排序（缺省 locale，root 规则），可打印 ASCII 内按 ICU 的主权重表 + 大小写次序复刻；
//   含其它字符时退回 UTF-16 码元比较（web 模型只拿它比 id 与 ISO 时刻，都是 ASCII）。
//
// 必须与夹具同步（lockstep）：夹具变化即按 web 新实现改这里与对应模块。

/// web 夹具与 Orkest web 的本地时区：Asia/Shanghai = UTC+8（无夏令时）。
const Duration orkestUtcOffset = Duration(hours: 8);

/// JS `Math.round`：半数向 +∞（`Math.round(-2.5) == -2`）。
int jsRound(num x) => (x + 0.5).floor();

/// JS `String(n)`：整数值不带小数点；其余按 Dart 的最短表示（与 JS 在常见量级一致）。
String jsNumberText(num n) {
  if (n is int) return '$n';
  if (n.isNaN) return 'NaN';
  if (n.isInfinite) return n > 0 ? 'Infinity' : '-Infinity';
  if (n == n.truncateToDouble() && n.abs() < 1e21) return '${n.toInt()}';
  return '$n';
}

/// JS `Date.parse`：毫秒时间戳；读不出为 null（JS 的 NaN）。
///
/// 带 `Z` / 偏移的按其偏移；不带偏移的「日期 + 时刻」按 [utcOffset] 本地时区；只有日期（`YYYY-MM-DD`）按 UTC。
int? jsDateParse(String text, {Duration utcOffset = orkestUtcOffset}) {
  final parsed = DateTime.tryParse(text);
  if (parsed == null) return null;
  if (parsed.isUtc) return parsed.millisecondsSinceEpoch;
  // Dart 把不带偏移的时刻按设备时区解读——按字段重建，再按 web 的规则定时区。
  final asUtc = DateTime.utc(parsed.year, parsed.month, parsed.day, parsed.hour, parsed.minute, parsed.second, parsed.millisecond);
  final dateOnly = RegExp(r'^[+-]?\d{4,6}-\d{2}-\d{2}$').hasMatch(text.trim());
  return dateOnly ? asUtc.millisecondsSinceEpoch : asUtc.millisecondsSinceEpoch - utcOffset.inMilliseconds;
}

/// JS `new Date(ms).toISOString()`（毫秒取整：JS 的时间值截断小数）。
String jsIsoString(num ms) => DateTime.fromMillisecondsSinceEpoch(ms.truncate(), isUtc: true).toIso8601String();

/// [ms] 在 [utcOffset] 本地时区下的年月日时分（`Date#getMonth` 等的等价物；`month` 从 1 起）。
DateTime jsLocalParts(int ms, {Duration utcOffset = orkestUtcOffset}) =>
    DateTime.fromMillisecondsSinceEpoch(ms + utcOffset.inMilliseconds, isUtc: true);

/// 两位补零（web `pad`）。
String jsPad2(int n) => '$n'.padLeft(2, '0');

/// JS `Array#sort` 的稳定排序：返回新列表，不改 [rows]。
List<T> stableSorted<T>(Iterable<T> rows, int Function(T a, T b) compare) {
  final list = List<T>.of(rows);
  if (list.length < 2) return list;
  final buffer = List<T>.of(list);
  void merge(List<T> src, List<T> dst, int lo, int mid, int hi) {
    var i = lo, j = mid, k = lo;
    while (i < mid && j < hi) {
      dst[k++] = compare(src[j], src[i]) < 0 ? src[j++] : src[i++];
    }
    while (i < mid) {
      dst[k++] = src[i++];
    }
    while (j < hi) {
      dst[k++] = src[j++];
    }
  }

  var src = list, dst = buffer;
  for (var width = 1; width < list.length; width *= 2) {
    for (var lo = 0; lo < list.length; lo += 2 * width) {
      final mid = lo + width < list.length ? lo + width : list.length;
      final hi = lo + 2 * width < list.length ? lo + 2 * width : list.length;
      merge(src, dst, lo, mid, hi);
    }
    final t = src;
    src = dst;
    dst = t;
  }
  return src;
}

// ICU root 排序下可打印 ASCII 的次序（node 22 `localeCompare` 实测）：空白 < 标点 < 符号 < 数字 < 字母（不分大小写，同字母小写在前）。
const _icuAsciiOrder = r''' _-,;:!?.'"()[]{}@*/\&#%`^+<=>|~$0123456789aAbBcCdDeEfFgGhHiIjJkKlLmMnNoOpPqQrRsStTuUvVwWxXyYzZ''';

final Map<int, int> _primary = () {
  final out = <int, int>{};
  var weight = 0;
  for (final c in _icuAsciiOrder.codeUnits) {
    final isUpper = c >= 0x41 && c <= 0x5A;
    out[c] = isUpper ? out[c + 0x20]! : ++weight;
  }
  return out;
}();

/// JS `a.localeCompare(b)` 的符号（-1 / 0 / 1）。
int jsLocaleCompare(String a, String b) {
  final ascii = a.codeUnits.every(_primary.containsKey) && b.codeUnits.every(_primary.containsKey);
  if (!ascii) return a.compareTo(b).sign;
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final d = _primary[a.codeUnitAt(i)]! - _primary[b.codeUnitAt(i)]!;
    if (d != 0) return d.sign;
  }
  if (a.length != b.length) return (a.length - b.length).sign;
  // 主权重相同：逐位比大小写（小写在前）。
  for (var i = 0; i < n; i++) {
    final ua = a.codeUnitAt(i) >= 0x41 && a.codeUnitAt(i) <= 0x5A;
    final ub = b.codeUnitAt(i) >= 0x41 && b.codeUnitAt(i) <= 0x5A;
    if (ua != ub) return ua ? 1 : -1;
  }
  return 0;
}
