import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

/// API 密钥：Windows 上存在系统的凭据保护里（flutter_secure_storage），不写进设置文件。
abstract class Secrets {
  Future<String> get(String key);
  Future<void> set(String key, String value);
}

class MemorySecrets implements Secrets {
  final Map<String, String> _m = {};

  @override
  Future<String> get(String key) async => _m[key] ?? '';

  @override
  Future<void> set(String key, String value) async => value.isEmpty ? _m.remove(key) : _m[key] = value;
}

/// 系统凭据存储；不可用时退回到数据目录里的一个文件（只做了简单混淆）。
/// Linux 只用于开发和测试，直接用文件：没有钥匙串服务时 libsecret 插件会让进程直接崩溃，Dart 这边捕获不到。
class DeviceSecrets implements Secrets {
  DeviceSecrets(this.home);

  final String home;
  final _store = const FlutterSecureStorage();
  bool _fallback = Platform.isLinux;

  File get _file => File(p.join(home, 'secrets.bin'));

  Map<String, String> _readFile() {
    try {
      final raw = base64Decode(_file.readAsStringSync());
      final bytes = [for (var i = 0; i < raw.length; i++) raw[i] ^ (0x5A + i) % 256];
      return Map<String, String>.from(jsonDecode(utf8.decode(bytes)) as Map);
    } catch (_) {
      return {};
    }
  }

  void _writeFile(Map<String, String> m) {
    final bytes = utf8.encode(jsonEncode(m));
    final enc = [for (var i = 0; i < bytes.length; i++) bytes[i] ^ (0x5A + i) % 256];
    _file.writeAsStringSync(base64Encode(enc));
  }

  @override
  Future<String> get(String key) async {
    if (!_fallback) {
      try {
        return await _store.read(key: 'litdesk.$key') ?? '';
      } catch (_) {
        _fallback = true;
      }
    }
    return _readFile()[key] ?? '';
  }

  @override
  Future<void> set(String key, String value) async {
    if (!_fallback) {
      try {
        if (value.isEmpty) {
          await _store.delete(key: 'litdesk.$key');
        } else {
          await _store.write(key: 'litdesk.$key', value: value);
        }
        return;
      } catch (_) {
        _fallback = true;
      }
    }
    final m = _readFile();
    if (value.isEmpty) {
      m.remove(key);
    } else {
      m[key] = value;
    }
    _writeFile(m);
  }
}
