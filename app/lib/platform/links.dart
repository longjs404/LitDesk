import 'dart:io';

import 'package:win32_registry/win32_registry.dart';

/// 在当前用户下登记 litdesk:// 链接（不需要管理员权限）。别的软件里点 litdesk:// 链接会打开 LitDesk。
void registerUrlScheme({String scheme = 'litdesk', String name = 'LitDesk'}) {
  if (!Platform.isWindows) return;
  try {
    final exe = Platform.resolvedExecutable;
    final command = '"$exe" "%1"';
    final base = CURRENT_USER.create('Software\\Classes\\$scheme');
    try {
      final cmd = base.create('shell\\open\\command');
      try {
        if (cmd.getString('') == command) return;
        base.setValue('', StringValue('URL:$name Protocol'));
        base.setValue('URL Protocol', const StringValue(''));
        cmd.setValue('', StringValue(command));
      } finally {
        cmd.close();
      }
    } finally {
      base.close();
    }
  } catch (_) {
    // 登记失败不影响使用，只是别的软件里的链接打不开 LitDesk
  }
}
