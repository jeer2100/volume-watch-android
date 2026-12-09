import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'services/quote.dart';
import 'services/store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  runApp(const App());
}

/// 前台服务回调
@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(TaskHandlerImpl());
}

class TaskHandlerImpl extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {
    fetchSnap().then((snap) {
      if (snap != null) saveSnap(snap);
    }).catchError((_) {});
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    return WithForegroundTask(
      child: MaterialApp(
        title: '量比盯盘助理',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFD32F2F)),
        ),
        home: const HomePage(),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _serviceOn = false;
  bool _loading = false;
  String _msg = '';
  List<Snap> _snaps = [];
  String _today = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _init();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _reload());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'volume_watch',
        channelName: '量比盯盘服务',
        channelDescription: '每5分钟扫描量比异动个股',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(60000),
        autoRunOnBoot: true,
        autoRunOnMyPackageReplaced: true,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
    final isRunning = await FlutterForegroundTask.isRunningService;
    if (mounted) setState(() => _serviceOn = isRunning);
    _reload();
  }

  void _reload() {
    final n = beijingNow();
    final today = n['date'] as String;
    if (mounted) {
      setState(() {
        _today = today;
        _snaps = snapsOfDate(today);
      });
    }
  }

  Future<void> _toggleService() async {
    if (_serviceOn) {
      await FlutterForegroundTask.stopService();
      if (mounted) setState(() => _serviceOn = false);
    } else {
      final NotificationPermission permission =
          await FlutterForegroundTask.checkNotificationPermission();
      if (permission != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
      if (Platform.isAndroid &&
          !await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
        await FlutterForegroundTask.requestIgnoreBatteryOptimization();
      }
      try {
        await FlutterForegroundTask.startService(
          serviceTypes: const <ForegroundServiceTypes>[
            ForegroundServiceTypes.dataSync,
          ],
          serviceId: 257,
          notificationTitle: '量比盯盘助理运行中',
          notificationText: '每5分钟扫描量比≥20个股',
          callback: startCallback,
        );
        if (mounted) setState(() => _serviceOn = true);
      } catch (e) {
        if (mounted) setState(() => _msg = '后台服务启动失败: $e');
      }
    }
  }

  Future<void> _manualFetch() async {
    if (_loading) return;
    if (mounted) setState(() => _loading = true);
    try {
      final snap = await fetchSnap();
      if (snap == null) {
        if (mounted) setState(() => _msg = '抓取失败：所有行情域名均不可用，请检查手机网络后重试');
      } else {
        saveSnap(snap);
        if (mounted) {
          setState(() => _msg = snap.stocks.isEmpty
              ? '${snap.node} 抓取完成：扫描 ${snap.totalScanned} 只，当前最高量比 ${snap.maxRatio.toStringAsFixed(1)}（非监控时段无符合条件是正常的）'
              : '${snap.node} 抓取完成：符合条件 ${snap.stocks.length} 只（扫描 ${snap.totalScanned} 只）');
        }
      }
    } catch (e) {
      if (mounted) setState(() => _msg = '抓取异常：$e');
    }
    _reload();
    if (mounted) setState(() => _loading = false);
  }

  void _clear() {
    clearSnaps();
    _reload();
    if (mounted) setState(() => _msg = '已清空本地数据');
  }

  void _showDetail(Snap snap) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${snap.date} ${snap.node} 明细'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('符合条件 ${snap.stocks.length} 只 · 扫描 ${snap.totalScanned} 只 · 最高量比 ${snap.maxRatio.toStringAsFixed(1)}',
                    style: const TextStyle(fontSize: 13, color: Colors.black54)),
                const SizedBox(height: 8),
                Text('筛选条件：量比≥20，0<涨幅≤5%（排除下跌与暴涨），虚拟量≥前5日最大单日量的2倍',
                    style: const TextStyle(fontSize: 12, color: Colors.black54)),
                const SizedBox(height: 4),
                Text('虚拟量＝当前成交量÷已交易${snap.tradedMinutes}分钟×240；放量倍数＝虚拟量÷前5日最大单日量',
                    style: const TextStyle(fontSize: 11, color: Colors.black45)),
                const SizedBox(height: 12),
                if (snap.stocks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: Text(
                        '本节点无符合条件股票\n当前全市场最高量比 ${snap.maxRatio.toStringAsFixed(1)}，'
                        '量比≥20 通常只在开盘半小时出现',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                    ),
                  )
                else
                  ...snap.stocks.map((s) => _stockRow(s)).toList(),
                if (snap.topStocks.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  const Text('全市场量比 Top5（参考）',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  ...snap.topStocks.map((s) => _stockRow(s)).toList(),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
        ],
      ),
    );
  }

  Widget _stockRow(Stock s) {
    final up = s.change >= 0;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFFEEEEEE))),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 70,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                Text(s.code, style: const TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('¥${s.price.toStringAsFixed(2)}', style: const TextStyle(fontSize: 13)),
                Text(
                  '${up ? '+' : ''}${s.change.toStringAsFixed(2)}%',
                  style: TextStyle(fontSize: 12, color: up ? Colors.red : Colors.green),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 66,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('量比 ${s.ratio.toStringAsFixed(1)}',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFFD32F2F))),
                if (s.volMultiple > 0)
                  Text('放量 ${s.volMultiple.toStringAsFixed(1)}倍',
                      style: const TextStyle(fontSize: 10, color: Color(0xFFD32F2F))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final latest = _snaps.isEmpty ? null : _snaps.last;
    return Scaffold(
      appBar: AppBar(
        title: const Text('量比盯盘助理'),
        backgroundColor: const Color(0xFFD32F2F),
        foregroundColor: Colors.white,
        actions: [
          IconButton(icon: const Icon(Icons.delete_outline), onPressed: _clear, tooltip: '清空数据'),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => _manualFetch(),
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            _buildStatusCard(),
            const SizedBox(height: 12),
            _buildSummary(latest),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('监控节点（9:30-10:00 / 13:00-13:30）',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  Text('${_snaps.length}/${kNodes.length}', style: const TextStyle(fontSize: 13, color: Colors.grey)),
                ],
              ),
            ),
            _buildTimeline(),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(_msg, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.circle, size: 10, color: _serviceOn ? Colors.green : Colors.grey),
                const SizedBox(width: 6),
                Text(_serviceOn ? '后台监控已开启' : '后台监控未开启',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 6),
            const Text('筛选：量比≥20、0<涨幅≤5%、虚拟量≥前5日最大量的2倍 · 每5分钟一个节点',
                style: const TextStyle(fontSize: 12, color: Colors.black54)),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _toggleService,
                    icon: Icon(_serviceOn ? Icons.stop : Icons.play_arrow),
                    label: Text(_serviceOn ? '停止监控' : '开启后台监控'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _loading ? null : _manualFetch,
                    icon: const Icon(Icons.refresh),
                    label: Text(_loading ? '抓取中…' : '立即抓取'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummary(Snap? latest) {
    final count = latest?.stocks.length ?? 0;
    return Card(
      color: const Color(0xFFD32F2F),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$_today ${latest != null ? latest.node + ' 节点' : '暂无数据'} · ${currentNode() == null ? '当前非监控时段' : '监控中'}',
                style: const TextStyle(fontSize: 13, color: Color(0xDDFFFFFF))),
            const SizedBox(height: 8),
            Row(
              children: [
                _summaryCell('$count', '符合条件'),
                _summaryCell('${latest?.totalScanned ?? 0}', '扫描股票'),
                _summaryCell(latest == null ? '—' : latest.maxRatio.toStringAsFixed(1), '最高量比'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryCell(String value, String label) => Expanded(
        child: Column(
          children: [
            Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Colors.white)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 11, color: Color(0xDDFFFFFF))),
          ],
        ),
      );

  Widget _buildTimeline() {
    final byNode = <String, Snap>{};
    for (final s in _snaps) {
      byNode[s.node] = s;
    }
    return Card(
      child: Column(
        children: kNodes.map((node) {
          final s = byNode[node];
          if (s == null) {
            return ListTile(
              dense: true,
              leading: SizedBox(width: 48, child: Text(node, style: const TextStyle(fontSize: 13, color: Colors.grey))),
              title: const Text('待更新', style: TextStyle(fontSize: 13, color: Colors.grey)),
            );
          }
          return ListTile(
            dense: true,
            leading: SizedBox(width: 48, child: Text(node, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
            title: Text('符合条件 ${s.stocks.length} 只', style: const TextStyle(fontSize: 13)),
            subtitle: s.stocks.isEmpty
                ? Text('最高量比 ${s.maxRatio.toStringAsFixed(1)}',
                    style: const TextStyle(fontSize: 11, color: Colors.grey))
                : Text('量比最高：${s.stocks.first.name} ${s.stocks.first.ratio.toStringAsFixed(1)}',
                    style: const TextStyle(fontSize: 11, color: Colors.grey)),
            trailing: const Icon(Icons.chevron_right, size: 18, color: Colors.grey),
            onTap: () => _showDetail(s),
          );
        }).toList(),
      ),
    );
  }
}
