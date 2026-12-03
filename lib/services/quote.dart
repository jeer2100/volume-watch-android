import 'dart:async';
import 'package:http/http.dart' as http;
import 'dart:convert';

/// 量比选股数据层
/// 筛选：全市场 量比 >= 20 且 涨幅 <= 3%
/// 扫描：固定扫描全市场所有个股（按接口 total 翻完每一页）
/// 节点：9:30-10:00 与 13:00-13:30，每 5 分钟一个节点（共 14 个）
class Stock {
  final String code;
  final String name;
  final double price;
  final double change; // 涨跌幅 %
  final double ratio; // 量比

  Stock({
    required this.code,
    required this.name,
    required this.price,
    required this.change,
    required this.ratio,
  });

  Map<String, dynamic> toJson() => {
        'code': code,
        'name': name,
        'price': price,
        'change': change,
        'ratio': ratio,
      };

  factory Stock.fromJson(Map<String, dynamic> j) => Stock(
        code: j['code'] as String,
        name: j['name'] as String,
        price: (j['price'] as num).toDouble(),
        change: (j['change'] as num).toDouble(),
        ratio: (j['ratio'] as num).toDouble(),
      );
}

class Snap {
  final String date;
  final String node;
  final List<Stock> stocks;
  final List<Stock> topStocks; // 全市场量比最高前5只（无论是否符合条件，供参考）
  final double maxRatio; // 本次扫描到的最高量比
  final int totalScanned; // 本节点实际扫描股票数
  final int ts;

  Snap({
    required this.date,
    required this.node,
    required this.stocks,
    List<Stock>? topStocks,
    this.maxRatio = 0,
    required this.totalScanned,
    required this.ts,
  }) : topStocks = topStocks ?? const <Stock>[];

  Map<String, dynamic> toJson() => {
        'date': date,
        'node': node,
        'stocks': stocks.map((s) => s.toJson()).toList(),
        'topStocks': topStocks.map((s) => s.toJson()).toList(),
        'maxRatio': maxRatio,
        'totalScanned': totalScanned,
        'ts': ts,
      };

  factory Snap.fromJson(Map<String, dynamic> j) => Snap(
        date: j['date'] as String,
        node: j['node'] as String,
        stocks: ((j['stocks'] as List?) ?? [])
            .map((s) => Stock.fromJson(s as Map<String, dynamic>))
            .toList(),
        topStocks: ((j['topStocks'] as List?) ?? [])
            .map((s) => Stock.fromJson(s as Map<String, dynamic>))
            .toList(),
        maxRatio: (j['maxRatio'] as num?)?.toDouble() ?? 0,
        totalScanned: (j['totalScanned'] as num?)?.toInt() ?? 0,
        ts: (j['ts'] as num?)?.toInt() ?? 0,
      );
}

/// 14 个监控节点：9:30-10:00 与 13:00-13:30，每 5 分钟
const List<String> kNodes = [
  '09:30', '09:35', '09:40', '09:45', '09:50', '09:55', '10:00',
  '13:00', '13:05', '13:10', '13:15', '13:20', '13:25', '13:30',
];

/// 东财行情接口域名（多域名回退）
/// push2delay 在当前网络环境实测可用，放首位；其余作为兜底
const List<String> kHosts = [
  'push2delay.eastmoney.com',
  'push2.eastmoney.com',
  '82.push2.eastmoney.com',
  'push2delay.eastmoney.com', // 瞬时波动时再试一次
];

const String _kUt = 'fa5fd1943c7b386f172d6893dbfba10b';
const String _kFields = 'f2,f3,f10,f12,f14';
// 沪深主板/创业板/科创板/北交所
const String _kFs = 'm:0+t:6,m:0+t:80,m:1+t:2,m:1+t:23,m:0+t:81+s:2048';

/// 每页条数与页数安全阀（全市场约 5900 只 → 约 60 页）
const int kPageSize = 100;
const int kMaxPages = 100;

int _nodeSec(String node) {
  final p = node.split(':');
  return int.parse(p[0]) * 3600 + int.parse(p[1]) * 60;
}

/// 北京时间现在
Map<String, dynamic> beijingNow() {
  final now = DateTime.now().toUtc().add(const Duration(hours: 8));
  final date = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  return {
    'year': now.year,
    'month': now.month,
    'day': now.day,
    'date': date,
    'weekday': now.weekday,
    'hour': now.hour,
    'minute': now.minute,
  };
}

/// 当前时间是否处于监控窗口，返回当前应抓的节点；否则返回 null
String? currentNode() {
  final n = beijingNow();
  if (n['weekday'] == 6 || n['weekday'] == 7) return null; // 周末
  final h = n['hour'] as int;
  final m = n['minute'] as int;
  final sec = h * 3600 + m * 60;
  for (final node in kNodes) {
    final ns = _nodeSec(node);
    // 每个节点覆盖其后的 5 分钟窗口（如 09:30 覆盖 09:30:00-09:34:59）
    if (sec >= ns && sec < ns + 300) return node;
  }
  return null;
}

/// 抓取一页行情数据
/// 使用 Uri.https + queryParameters，避免 fs 中的 + 号被当作空格
Future<Map<String, dynamic>?> _fetchPage(
  String host,
  int pn,
  int pz, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final uri = Uri.https(host, '/api/qt/clist/get', <String, String>{
    'pn': '$pn',
    'pz': '$pz',
    'po': '1',
    'np': '1',
    'fltt': '2',
    'invt': '2',
    'fid': 'f10',
    'fs': _kFs,
    'fields': _kFields,
    'ut': _kUt,
  });
  try {
    final resp = await http.get(uri, headers: <String, String>{
      'User-Agent': 'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36',
      'Referer': 'https://quote.eastmoney.com/',
      'Accept': '*/*',
    }).timeout(timeout);
    if (resp.statusCode != 200) return null;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (data['rc'] != 0) return null;
    return data['data'] as Map<String, dynamic>?;
  } catch (_) {
    return null;
  }
}

/// 抓取指定页，依次尝试所有域名（优先上次成功的域名）
Future<Map<String, dynamic>?> _fetchPageAny(
  int pn, {
  String? preferredHost,
}) async {
  final hosts = <String>[
    if (preferredHost != null) preferredHost,
    ...kHosts.where((h) => h != preferredHost),
  ];
  for (final host in hosts) {
    final data = await _fetchPage(
      host,
      pn,
      kPageSize,
      timeout: const Duration(seconds: 6),
    );
    if (data != null) return data;
  }
  return null;
}

double? _num(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  final s = v.toString();
  if (s == '-' || s.isEmpty || s == 'null') return null;
  return double.tryParse(s);
}

/// 固定扫描全市场并按条件筛选
/// 条件：量比 >= 20 且 涨幅 <= 3%
/// 策略：按接口 total 翻完所有页，不再因为量比跌破阈值而提前停止
/// 输出：符合条件的个股按量比从大到小排序
Future<Snap?> fetchSnap() async {
  final now = beijingNow();
  final date = now['date'] as String;
  final node = currentNode() ?? _nearestNode();

  final first = await _fetchPageAny(1);
  if (first == null) return null;

  final totalNum = _num(first['total'])?.toInt() ?? 0;
  final pages = totalNum > 0
      ? ((totalNum + kPageSize - 1) ~/ kPageSize).clamp(1, kMaxPages)
      : 1;

  final List<Stock> hits = [];
  final List<Stock> top = [];
  double maxRatio = 0;
  int scanned = 0;

  for (var pn = 1; pn <= pages; pn++) {
    final data = pn == 1 ? first : await _fetchPageAny(pn);
    if (data == null) continue; // 该页所有域名都失败，跳过继续下一页

    final page = (data['diff'] as List?) ?? [];
    for (final item in page) {
      final m = item as Map<String, dynamic>;
      final ratio = _num(m['f10']);
      final change = _num(m['f3']);
      final price = _num(m['f2']);
      scanned++;
      if (ratio == null || change == null || price == null) continue;
      if (ratio > maxRatio) maxRatio = ratio;
      final stock = Stock(
        code: (m['f12'] ?? '').toString(),
        name: (m['f14'] ?? '').toString(),
        price: price,
        change: change,
        ratio: ratio,
      );
      if (top.length < 5) top.add(stock);
      // 量比 >= 20，涨幅 <= 3%（包含下跌股）
      if (ratio >= 20 && change <= 3.0) hits.add(stock);
    }
    // 轻微限速，避免连续请求被接口限流
    if (pn < pages) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
  }

  // 按量比从大到小排序
  hits.sort((a, b) => b.ratio.compareTo(a.ratio));
  top.sort((a, b) => b.ratio.compareTo(a.ratio));
  return Snap(
    date: date,
    node: node,
    stocks: hits,
    topStocks: top.take(5).toList(),
    maxRatio: maxRatio,
    totalScanned: scanned,
    ts: DateTime.now().millisecondsSinceEpoch,
  );
}

String _nearestNode() {
  final n = beijingNow();
  final h = n['hour'] as int;
  final m = n['minute'] as int;
  final sec = h * 3600 + m * 60;
  String best = kNodes.first;
  int bestDiff = 1 << 30;
  for (final node in kNodes) {
    final d = (_nodeSec(node) - sec).abs();
    if (d < bestDiff) {
      bestDiff = d;
      best = node;
    }
  }
  return best;
}
