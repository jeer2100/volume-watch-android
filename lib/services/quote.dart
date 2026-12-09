import 'dart:async';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'dart:convert';

/// 量比选股数据层（v1.0.7 升级）
/// 筛选：全市场 量比 >= 20 且 0 < 涨幅 <= 5%（排除下跌/平盘，排除涨幅>5%）
///      且 虚拟成交量 >= 前5个交易日中最大单日成交量的 2 倍
/// 虚拟成交量 = 当前累计成交量 ÷ 已交易分钟数 × 240（全天交易分钟）
/// 扫描：固定扫描全市场所有个股（按接口 total 翻完每一页）
/// 节点：9:30-10:00 与 13:00-13:30，每 5 分钟一个节点（共 14 个）
class Stock {
  final String code;
  final String name;
  final double price;
  final double change; // 涨跌幅 %
  final double ratio; // 量比
  final double volume; // 当前累计成交量（手）
  final double virtualVol; // 虚拟成交量（手）= volume / 已交易分钟 × 240
  final double maxPrevVol; // 前5个交易日中最大单日成交量（手）
  final double volMultiple; // 虚拟量 / 前5日最大量 的倍数

  Stock({
    required this.code,
    required this.name,
    required this.price,
    required this.change,
    required this.ratio,
    this.volume = 0,
    this.virtualVol = 0,
    this.maxPrevVol = 0,
    this.volMultiple = 0,
  });

  Map<String, dynamic> toJson() => {
        'code': code,
        'name': name,
        'price': price,
        'change': change,
        'ratio': ratio,
        'volume': volume,
        'virtualVol': virtualVol,
        'maxPrevVol': maxPrevVol,
        'volMultiple': volMultiple,
      };

  factory Stock.fromJson(Map<String, dynamic> j) => Stock(
        code: j['code'] as String,
        name: j['name'] as String,
        price: (j['price'] as num).toDouble(),
        change: (j['change'] as num).toDouble(),
        ratio: (j['ratio'] as num).toDouble(),
        volume: (j['volume'] as num?)?.toDouble() ?? 0,
        virtualVol: (j['virtualVol'] as num?)?.toDouble() ?? 0,
        maxPrevVol: (j['maxPrevVol'] as num?)?.toDouble() ?? 0,
        volMultiple: (j['volMultiple'] as num?)?.toDouble() ?? 0,
      );
}

class Snap {
  final String date;
  final String node;
  final List<Stock> stocks;
  final List<Stock> topStocks; // 全市场量比最高前5只（无论是否符合条件，供参考）
  final double maxRatio; // 本次扫描到的最高量比
  final int totalScanned; // 本节点实际扫描股票数
  final int tradedMinutes; // 抓取时已交易分钟数（用于解释虚拟量）
  final int ts;

  Snap({
    required this.date,
    required this.node,
    required this.stocks,
    List<Stock>? topStocks,
    this.maxRatio = 0,
    required this.totalScanned,
    this.tradedMinutes = 0,
    required this.ts,
  }) : topStocks = topStocks ?? const <Stock>[];

  Map<String, dynamic> toJson() => {
        'date': date,
        'node': node,
        'stocks': stocks.map((s) => s.toJson()).toList(),
        'topStocks': topStocks.map((s) => s.toJson()).toList(),
        'maxRatio': maxRatio,
        'totalScanned': totalScanned,
        'tradedMinutes': tradedMinutes,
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
        tradedMinutes: (j['tradedMinutes'] as num?)?.toInt() ?? 0,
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

/// 东财K线接口域名（取前5个交易日成交量）
const List<String> kKlineHosts = [
  'push2his.eastmoney.com',
  '63.push2his.eastmoney.com',
  'push2his.eastmoney.com',
];

const String _kUt = 'fa5fd1943c7b386f172d6893dbfba10b';
// f2现价 f3涨幅 f5成交量(手) f10量比 f12代码 f14名称
const String _kFields = 'f2,f3,f5,f10,f12,f14';
// 沪深主板/创业板/科创板/北交所
const String _kFs = 'm:0+t:6,m:0+t:80,m:1+t:2,m:1+t:23,m:0+t:81+s:2048';

/// 每页条数与页数安全阀（全市场约 5900 只 → 约 60 页）
const int kPageSize = 100;
const int kMaxPages = 100;

/// 筛选阈值
const double kMinRatio = 20.0; // 量比下限
const double kMaxChange = 5.0; // 涨幅上限（%）：排除涨幅>5%
const double kVolMultiple = 2.0; // 虚拟量需 ≥ 前5日最大量 × 2
const int kFullDayMinutes = 240; // A股全天交易分钟数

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

/// 当前已交易分钟数（用于虚拟成交量外推）
/// 09:30-11:30 = 120分钟，13:00-15:00 = 120分钟
int tradedMinutes() {
  final n = beijingNow();
  final t = (n['hour'] as int) * 60 + (n['minute'] as int);
  const amStart = 9 * 60 + 30; // 570
  const amEnd = 11 * 60 + 30; // 690
  const pmStart = 13 * 60; // 780
  const pmEnd = 15 * 60; // 900
  if (t < amStart) return 0;
  if (t <= amEnd) return t - amStart;
  if (t < pmStart) return 120; // 午休时段，按上午收盘计
  if (t <= pmEnd) return 120 + (t - pmStart);
  return kFullDayMinutes;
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

/// 抓取某股前5个交易日成交量（手）
/// 返回按时间排序的最近5个交易日成交量；失败返回 null
Future<List<double>?> _fetchPrev5Volumes(String code, String today) async {
  final secid = (code.startsWith('6') || code.startsWith('9')) ? '1.$code' : '0.$code';
  for (final host in kKlineHosts) {
    final uri = Uri.https(host, '/api/qt/stock/kline/get', <String, String>{
      'secid': secid,
      'fields1': 'f1,f2,f3,f4,f5,f6',
      'fields2': 'f51,f52,f53,f54,f55,f56,f57,f58',
      'klt': '101', // 日K
      'fqt': '1', // 前复权
      'end': '20500101',
      'lmt': '8', // 多取几条，过滤掉当天后取最近5条
      'ut': _kUt,
    });
    try {
      final resp = await http.get(uri, headers: <String, String>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36',
        'Referer': 'https://quote.eastmoney.com/',
        'Accept': '*/*',
      }).timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) continue;
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final dd = data['data'] as Map<String, dynamic>?;
      final klines = (dd?['klines'] as List?) ?? [];
      final vols = <double>[];
      for (final line in klines) {
        final parts = line.toString().split(',');
        if (parts.length < 6) continue;
        final d = parts[0];
        if (d.compareTo(today) >= 0) continue; // 排除今天及以后（当天未收盘）
        final v = double.tryParse(parts[5]); // f56 成交量（手）
        if (v != null && v > 0) vols.add(v);
      }
      if (vols.length >= 5) return vols.sublist(vols.length - 5);
    } catch (_) {}
  }
  return null;
}

/// 前5日成交量缓存（同一交易日不变，避免每5分钟重复请求）
class _VolCache {
  final String date;
  final List<double> vols;
  _VolCache(this.date, this.vols);
}

final Map<String, _VolCache> _volCache = <String, _VolCache>{};

Future<List<double>?> _prev5Volumes(String code, String today) async {
  final cached = _volCache[code];
  if (cached != null && cached.date == today && cached.vols.length >= 5) {
    return cached.vols;
  }
  final vols = await _fetchPrev5Volumes(code, today);
  if (vols != null && vols.length >= 5) {
    _volCache[code] = _VolCache(today, vols);
  }
  return vols;
}

double? _num(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  final s = v.toString();
  if (s == '-' || s.isEmpty || s == 'null') return null;
  return double.tryParse(s);
}

/// 判断单只股票是否满足放量条件，满足则返回带成交量信息的 Stock
Future<Stock?> _checkVolume(Stock s, String today, int mins) async {
  final prev5 = await _prev5Volumes(s.code, today);
  if (prev5 == null) return null; // 拿不到历史量，保守排除
  final maxPrev = prev5.reduce(max);
  if (maxPrev <= 0) return null;
  final m = mins < 1 ? 1 : mins;
  final virtualVol = s.volume * kFullDayMinutes / m;
  final multiple = virtualVol / maxPrev;
  if (multiple < kVolMultiple) return null;
  return Stock(
    code: s.code,
    name: s.name,
    price: s.price,
    change: s.change,
    ratio: s.ratio,
    volume: s.volume,
    virtualVol: virtualVol,
    maxPrevVol: maxPrev,
    volMultiple: multiple,
  );
}

/// 固定扫描全市场并按条件筛选
/// 条件：量比 >= 20 且 0 < 涨幅 <= 5% 且 虚拟量 >= 前5日最大单日量 × 2
/// 策略：按接口 total 翻完所有页，对初筛候选股再做放量判断
/// 输出：符合条件的个股按放量倍数从大到小排序
Future<Snap?> fetchSnap() async {
  final now = beijingNow();
  final date = now['date'] as String;
  final node = currentNode() ?? _nearestNode();
  final mins = tradedMinutes();

  // 清理非当日的成交量缓存
  _volCache.removeWhere((_, v) => v.date != date);

  final first = await _fetchPageAny(1);
  if (first == null) return null;

  final totalNum = _num(first['total'])?.toInt() ?? 0;
  final pages = totalNum > 0
      ? ((totalNum + kPageSize - 1) ~/ kPageSize).clamp(1, kMaxPages)
      : 1;

  final List<Stock> candidates = []; // 通过量比+涨幅初筛的股票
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
      final volume = _num(m['f5']);
      scanned++;
      if (ratio == null || change == null || price == null) continue;
      if (ratio > maxRatio) maxRatio = ratio;
      final stock = Stock(
        code: (m['f12'] ?? '').toString(),
        name: (m['f14'] ?? '').toString(),
        price: price,
        change: change,
        ratio: ratio,
        volume: volume ?? 0,
      );
      if (top.length < 5) top.add(stock);
      // 初筛：量比 >= 20 且 0 < 涨幅 <= 5%（排除下跌/平盘与涨幅>5%）
      if (ratio >= kMinRatio && change > 0 && change <= kMaxChange && volume != null && volume > 0) {
        candidates.add(stock);
      }
    }
    // 轻微限速，避免连续请求被接口限流
    if (pn < pages) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
  }

  // 对初筛候选股并发做放量判断（分批，避免过度并发被限流）
  final List<Stock> hits = <Stock>[];
  const int batchSize = 8;
  for (int i = 0; i < candidates.length; i += batchSize) {
    final batch = candidates.skip(i).take(batchSize).toList();
    final results = await Future.wait<Stock?>(
      batch.map((s) => _checkVolume(s, date, mins)),
    );
    for (final r in results) {
      if (r != null) hits.add(r);
    }
  }

  // 按放量倍数从大到小排序
  hits.sort((a, b) => b.volMultiple.compareTo(a.volMultiple));
  top.sort((a, b) => b.ratio.compareTo(a.ratio));
  return Snap(
    date: date,
    node: node,
    stocks: hits,
    topStocks: top.take(5).toList(),
    maxRatio: maxRatio,
    totalScanned: scanned,
    tradedMinutes: mins,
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
