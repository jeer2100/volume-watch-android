import 'dart:io';
import 'dart:convert';
import 'quote.dart';

const String _kFile = 'volume_watch_snaps.json';

File _storeFile() => File('${Directory.systemTemp.path}/$_kFile');

/// 读取所有快照
List<Snap> loadSnaps() {
  try {
    final f = _storeFile();
    if (!f.existsSync()) return [];
    final data = jsonDecode(f.readAsStringSync()) as List;
    return data.map((x) => Snap.fromJson(x as Map<String, dynamic>)).toList();
  } catch (e) {
    return [];
  }
}

/// 保存一个快照（同一 date+node 覆盖）
void saveSnap(Snap snap) {
  final all = loadSnaps();
  all.removeWhere((s) => s.date == snap.date && s.node == snap.node);
  all.add(snap);
  all.sort((a, b) {
    if (a.date != b.date) return a.date.compareTo(b.date);
    return a.node.compareTo(b.node);
  });
  try {
    _storeFile().writeAsStringSync(jsonEncode(all.map((s) => s.toJson()).toList()));
  } catch (e) {
    // 存储失败不影响抓取
  }
}

/// 清空
void clearSnaps() {
  try {
    if (_storeFile().existsSync()) _storeFile().deleteSync();
  } catch (e) {}
}

/// 取某日快照，按节点排序
List<Snap> snapsOfDate(String date) {
  final list = loadSnaps().where((s) => s.date == date).toList();
  list.sort((a, b) => a.node.compareTo(b.node));
  return list;
}
