// 秘密存储（F044 T013，design §3「客户端本地」，DQ-004）：列表缓存的加密钥匙（按 Host 分区）与 DeepSeek Key（App 级）。
//
// 生产实现是 flutter_secure_storage（Android：Keystore 包裹的密钥，存储用 AES-GCM）。2026-11-29 改版（T057）：Host 的登录凭据
// （中继令牌、设备身份私钥）归 dsh-go 的 dsh-remote，本层不再保存 cookie、设备证书与 SSH 私钥。
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 底层键值存储（生产：[SecureSecretStore]；测试：[MemorySecretStore]）。
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<Iterable<String>> keys();
}

class MemorySecretStore implements SecretStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<Iterable<String>> keys() async => values.keys.toList();
}

class SecureSecretStore implements SecretStore {
  SecureSecretStore([FlutterSecureStorage? storage])
      : _s = storage ?? const FlutterSecureStorage(aOptions: AndroidOptions(storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding));
  final FlutterSecureStorage _s;
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
  @override
  Future<Iterable<String>> keys() async => (await _s.readAll()).keys;
}

/// 按 Host 分区的秘密。key 形如 `host/<hostId>/<名>`。
class Vault {
  Vault(this._store);
  final SecretStore _store;

  static String _key(String hostId, String name) => 'host/$hostId/$name';

  Future<String?> read(String hostId, String name) => _store.read(_key(hostId, name));
  Future<void> write(String hostId, String name, String value) => _store.write(_key(hostId, name), value);
  Future<void> delete(String hostId, String name) => _store.delete(_key(hostId, name));

  Future<Set<String>> hostsWith(String name) async {
    final suffix = '/$name';
    return {
      for (final key in await _store.keys())
        if (key.startsWith('host/') && key.endsWith(suffix)) key.substring(5, key.length - suffix.length),
    };
  }

  /// 删掉这个 Host 的全部秘密（移除 Host、「退出并清除」）。
  Future<void> deleteHost(String hostId) async {
    final prefix = 'host/$hostId/';
    for (final k in (await _store.keys()).where((k) => k.startsWith(prefix)).toList()) {
      await _store.delete(k);
    }
  }

  /// 不按 Host 分区的秘密（key 形如 `app/<名>`）：目前只有 DeepSeek API Key（[AppSecretKeys.deepSeekApiKey]，只用于云端语音识别，
  /// NFR-004）。移除 Host、「退出并清除」、证书吊销都不动这一区。
  Future<String?> readApp(String name) => _store.read('app/$name');
  Future<void> writeApp(String name, String value) => _store.write('app/$name', value);
  Future<void> deleteApp(String name) => _store.delete('app/$name');
}

/// App 级秘密的名字（[Vault.readApp]）。
abstract final class AppSecretKeys {
  static const deepSeekApiKey = 'deepseek_api_key';
}
