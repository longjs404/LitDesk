import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 数据存放位置。
/// 优先级：环境变量 LITDESK2_HOME（开发、测试用）> exe 旁边有 portable.txt 时放在 exe 旁边的 data 文件夹（免安装版）> 系统的应用数据目录。
/// 和 1.0 的数据目录、数据库文件名都不同，两个版本可以同时用。
class AppPaths {
  AppPaths(this.home, {this.portable = false}) {
    for (final d in [home, exportsDir, cacheDir, p.dirname(snapshotPath)]) {
      Directory(d).createSync(recursive: true);
    }
  }

  final String home;
  final bool portable;

  String get dbPath => p.join(home, 'litdesk2.db');
  String get snapshotPath => p.join(home, 'snapshots', 'endnote_snapshot.sqlite');
  String get exportsDir => p.join(home, 'exports');
  String get cacheDir => p.join(home, 'cache');
  String get pdfrxCacheDir => p.join(cacheDir, 'pdfrx');

  static String get exeDir => p.dirname(Platform.resolvedExecutable);

  static Future<AppPaths> resolve() async {
    final env = Platform.environment['LITDESK2_HOME'];
    if (env != null && env.trim().isNotEmpty) return AppPaths(env.trim());
    if (File(p.join(exeDir, 'portable.txt')).existsSync()) {
      final d = p.join(exeDir, 'data');
      try {
        Directory(d).createSync(recursive: true);
        final probe = File(p.join(d, '.write_test'))..writeAsStringSync('ok');
        probe.deleteSync();
        return AppPaths(d, portable: true);
      } catch (_) {
        // 放在没有写权限的位置（例如 Program Files）时退回系统目录
      }
    }
    return AppPaths((await getApplicationSupportDirectory()).path);
  }

  /// LitDesk 1.0 数据库可能的位置（导入用），存在的排在前面。
  static List<String> v1DbCandidates() {
    final env = Platform.environment;
    final dirs = <String>[
      if ((env['LITDESK_HOME'] ?? '').isNotEmpty) env['LITDESK_HOME']!,
      if ((env['LOCALAPPDATA'] ?? '').isNotEmpty) p.join(env['LOCALAPPDATA']!, 'LitDesk'),
      if ((env['USERPROFILE'] ?? '').isNotEmpty) p.join(env['USERPROFILE']!, 'LitDesk'),
      if ((env['HOME'] ?? '').isNotEmpty) p.join(env['HOME']!, 'LitDesk'),
    ];
    final out = [for (final d in dirs) p.join(d, 'litdesk.db')];
    out.sort((a, b) => (File(b).existsSync() ? 1 : 0) - (File(a).existsSync() ? 1 : 0));
    return out;
  }
}
