// 加密的列表级缓存（F044 T013，spec NFR-004，design §3「客户端本地」）。
//
// 只缓存列表级字段：任务行、会话行、收件箱条目（code、summary、标题、at）与项目列表——**不含**消息、审批 subject、提问、
// 产物、dsh 会话（离线时不知道成员清单，不能判定）、项目目录与文件内容、git 状态与 diff、运行时视图。
// 每个 Host 一个文件，AES-256-GCM 加密（钥匙在 vault：Keystore 包裹，按 Host 分区），文件头带格式版本，不符即丢弃。
// 清除时机：带网关标记的 403 / 重新配对 / 移除 Host / 「退出并清除」清；dsh 401 与解码失败不清；切换 Host 不清也不读对方。
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'vault.dart';

const cacheFormatVersion = 1;
const _cacheKeyName = 'cache_key';

/// 列表缓存只收这些键；每个键收到的字段由 [_allowedFields] 裁剪。
const _allowedFields = <String, Set<String>>{
  'inbox': {'code', 'sourceKey', 'summary', 'taskTitle', 'roomTitle', 'at', 'roomId', 'taskId'},
  'tasks': {'taskId', 'key', 'title', 'state', 'projectId', 'projectTitle', 'needsAttention', 'lastActivityAt', 'createdAt', 'pinned', 'lifecycle', 'roomId'},
  'rooms': {'roomId', 'title', 'state', 'taskId', 'lastActivityAt', 'createdAt', 'pinned', 'archivedAt', 'taskLifecycle'},
  'projects': {'id', 'project_id', 'title', 'state'},
};

/// 把一行裁成缓存允许的字段（其余丢掉，绝不落盘）。
Map<String, Object?> trimForCache(String key, Map<String, Object?> row) {
  final allowed = _allowedFields[key];
  if (allowed == null) throw ArgumentError.value(key, 'key', '不缓存的列表');
  return {for (final e in row.entries) if (allowed.contains(e.key)) e.key: e.value};
}

class ListCache {
  ListCache({required this.dir, required this.vault, Random? random}) : _random = random ?? Random.secure();
  final Directory dir;
  final Vault vault;
  final Random _random;
  final _aes = AesGcm.with256bits();

  File _file(String hostId) => File('${dir.path}/cache-${hostId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.bin');

  Future<SecretKey> _key(String hostId) async {
    final stored = await vault.read(hostId, _cacheKeyName);
    if (stored != null) return SecretKey(base64.decode(stored));
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    await vault.write(hostId, _cacheKeyName, base64.encode(bytes));
    return SecretKey(bytes);
  }

  /// 读整份缓存（各列表的最后快照）；没有 / 版本不符 / 解不开都返回空（丢弃）。
  Future<Map<String, List<Map<String, Object?>>>> read(String hostId) async {
    final f = _file(hostId);
    if (!f.existsSync()) return {};
    try {
      final bytes = await f.readAsBytes();
      if (bytes.length < 1 + 12 + 16 || bytes[0] != cacheFormatVersion) {
        await f.delete();
        return {};
      }
      final nonce = bytes.sublist(1, 13);
      final mac = bytes.sublist(bytes.length - 16);
      final ct = bytes.sublist(13, bytes.length - 16);
      final plain = await _aes.decrypt(SecretBox(ct, nonce: nonce, mac: Mac(mac)), secretKey: await _key(hostId), aad: [cacheFormatVersion]);
      final j = jsonDecode(utf8.decode(plain)) as Map<String, Object?>;
      return {
        for (final e in j.entries) e.key: [for (final r in e.value as List) (r as Map).cast<String, Object?>()],
      };
    } on Object {
      if (f.existsSync()) await f.delete();
      return {};
    }
  }

  final Map<String, Future<void>> _chains = {};
  int _seq = 0;

  /// 写一个列表的快照（裁剪后整体替换该键）。同一 Host 的写入串行（读-改-写整文件，并发会互相覆盖）；
  /// 缓存是尽力而为：写失败只丢这一次，不影响界面。
  Future<void> put(String hostId, String key, List<Map<String, Object?>> rows) {
    final prev = _chains[hostId] ?? Future<void>.value();
    final next = prev.then((_) => _put(hostId, key, rows)).catchError((Object _) {});
    _chains[hostId] = next;
    return next;
  }

  Future<void> _put(String hostId, String key, List<Map<String, Object?>> rows) async {
    final all = await read(hostId);
    all[key] = [for (final r in rows) trimForCache(key, r)];
    final nonce = List<int>.generate(12, (_) => _random.nextInt(256));
    final box = await _aes.encrypt(utf8.encode(jsonEncode(all)), secretKey: await _key(hostId), nonce: nonce, aad: [cacheFormatVersion]);
    final out = BytesBuilder()
      ..addByte(cacheFormatVersion)
      ..add(box.nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    await dir.create(recursive: true);
    final f = _file(hostId);
    final tmp = File('${f.path}.${_seq++}.tmp');
    await tmp.writeAsBytes(out.toBytes(), flush: true);
    await tmp.rename(f.path);
  }

  /// 清掉该 Host 的缓存与缓存钥匙。
  Future<void> clear(String hostId) async {
    await _chains[hostId];
    final f = _file(hostId);
    if (f.existsSync()) await f.delete();
    await vault.delete(hostId, _cacheKeyName);
  }
}
