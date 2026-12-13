// Orkest 部分的组合根（F044；T057 迁入 dsh-go 分叉）：可替换的服务在这里打包，经 Riverpod 注入（测试用替身 Host / 替身认证 /
// 内存存储替换）。连接（dsh-remote 登录、选路、重连）归 dsh-go：挂载层把 dsh-go 当前连着的 Host 与它的 `DshClient` 推进
// [OrkestHosts]，槽经它取连接（state/host_registry.dart）。
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/contract.dart';
import '../background/watch_platform.dart';
import '../security/cache.dart';
import '../security/vault.dart';
import '../state/host_registry.dart';
import '../state/hosts.dart';
import '../speech/cloud_speech.dart';
import '../state/cover_display.dart';
import '../voice/local_model.dart';
import '../voice/voice_platform.dart';
import '../voice/voice_seams.dart';
import 'boot.dart' show orkestServicesBootProvider;

/// 小的持久化键值（Host 档案列表、设置）：生产写应用私有目录下的 JSON 文件，测试用内存。不放秘密（秘密在 vault）。
abstract interface class KeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);
}

class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async => value == null ? values.remove(key) : values[key] = value;
}

class FileKeyValueStore implements KeyValueStore {
  FileKeyValueStore(this.dir);
  final Directory dir;
  File _file(String key) => File('${dir.path}/${key.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_')}.json');
  @override
  Future<String?> read(String key) async {
    final f = _file(key);
    return f.existsSync() ? f.readAsString() : null;
  }

  @override
  Future<void> write(String key, String? value) async {
    final f = _file(key);
    if (value == null) {
      if (f.existsSync()) await f.delete();
      return;
    }
    await dir.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(value, flush: true);
    await tmp.rename(f.path);
  }
}

/// 把导出的文本（诊断包等）存成文件，返回给用户看的位置。生产：应用的外部存储目录；测试：内存。
abstract interface class FileExporter {
  Future<String> save(String name, String text);
}

/// 产物下载（FR-007）：把字节存进系统「下载」目录，返回给用户看的位置。生产：MainActivity 的 MediaStore 通道；测试：内存。
abstract interface class DownloadSaver {
  Future<String> saveBytes(String name, Uint8List bytes, {String? mime});
}

class MemoryDownloads implements DownloadSaver {
  final Map<String, Uint8List> files = {};
  @override
  Future<String> saveBytes(String name, Uint8List bytes, {String? mime}) async {
    files[name] = bytes;
    return '下载/$name';
  }
}

class DirectoryExporter implements FileExporter {
  DirectoryExporter(this.dir);
  final Directory dir;
  @override
  Future<String> save(String name, String text) async {
    await dir.create(recursive: true);
    final f = File('${dir.path}/$name');
    await f.writeAsString(text, flush: true);
    return f.path;
  }
}

class MemoryExporter implements FileExporter {
  final Map<String, String> files = {};
  @override
  Future<String> save(String name, String text) async {
    files[name] = text;
    return name;
  }
}

/// dsh-go 当前连着的 Host（挂载层从 `activeConnectionProvider` 推进来），兼作槽的连接来源。
/// 只有一台：dsh-go 同一时刻只连一台 Host，切换由 dsh-go 先断旧连接（不变量 4）。
class OrkestHosts extends ChangeNotifier implements HostClientSource {
  HostProfile? _current;
  HostClient? _client;
  final _changes = StreamController<void>.broadcast();

  HostProfile? get current => _current;
  List<HostProfile> get all => [?_current];

  /// dsh-go 的连接变了：[profile] 为 null 表示没连任何远程 Host（本机 / 未登录）。
  void update(HostProfile? profile, HostClient? client) {
    final sameHost = profile?.hostId == _current?.hostId && profile?.name == _current?.name;
    final sameClient = identical(client?.client, _client?.client);
    _current = profile;
    _client = profile == null ? null : client;
    if (!sameClient || !sameHost) _changes.add(null);
    if (!sameHost) notifyListeners();
  }

  @override
  HostClient? clientFor(String hostId) => _current?.hostId == hostId ? _client : null;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  void dispose() {
    unawaited(_changes.close());
    super.dispose();
  }
}

class AppServices {
  AppServices({
    required this.registry,
    required this.hosts,
    required this.vault,
    required this.network,
    required this.schema,
    this.cache,
    FileExporter? exporter,
    DownloadSaver? downloads,
    KeyValueStore? prefs,
    WatchPlatform? watch,
    VoiceSeams? voice,
    this.cover,
    DateTime Function()? clock,
  })  : clock = clock ?? DateTime.now,
        watch = watch ?? MemoryWatchPlatform(),
        voice = voice ?? VoiceSeams.memory(),
        prefs = prefs ?? MemoryKeyValueStore(),
        exporter = exporter ?? MemoryExporter(),
        downloads = downloads ?? MemoryDownloads();

  final HostRegistry registry;
  final OrkestHosts hosts;
  final Vault vault;

  final NetworkMonitor network;
  final ContractSchema schema;

  /// 加密列表缓存（NFR-004）；测试里可以不给。
  final ListCache? cache;
  final FileExporter exporter;
  final DownloadSaver downloads;

  /// 本机界面偏好（任务面 / 会话面的排序选择等，与 web 记在 localStorage 同义）；不含秘密。
  final KeyValueStore prefs;

  /// 守候的平台侧（前台服务、本地通知、深链；T022）。生产：`orkest_go/watch` 通道；测试缺省：内存替身。
  final WatchPlatform watch;

  /// 语音输入的平台四件（录音机、系统听写、本机模型、云端识别；T017）。生产：`orkest_go/voice` 通道 + sherpa-onnx +
  /// DeepSeek；测试缺省：内存替身（不录音、不出网）。
  final VoiceSeams voice;

  /// 当前窗口是否在竖折叠外屏上（外屏提示的措辞，FR-019 / Q-024）；null = 按外屏处理（原生半边随 T045 真机核对接上）。
  final CoverDisplayProbe? cover;
  final DateTime Function() clock;

  /// 生产用：dsh-go 给的连接、Keystore vault、应用私有目录。
  static AppServices production({
    required String schemaJson,
    required Directory dataDir,
    required NetworkMonitor network,
    required OrkestHosts hosts,
    Directory? exportDir,
    ListCache? listCache,
    DownloadSaver? downloads,
    WatchPlatform? watch,
  }) {
    final schema = ContractSchema.parse(schemaJson);
    final vault = Vault(SecureSecretStore());
    final cache = listCache ?? ListCache(dir: Directory('${dataDir.path}/cache'), vault: vault);
    final voiceChannel = VoiceChannel();
    return AppServices(
      cache: cache,
      exporter: DirectoryExporter(exportDir ?? Directory('${dataDir.path}/exports')),
      downloads: downloads,
      registry: HostRegistry(clients: hosts, schema: schema, network: network),
      hosts: hosts,
      prefs: FileKeyValueStore(dataDir),
      watch: watch,
      voice: VoiceSeams(
        recorder: ChannelRecorder(voiceChannel),
        dictation: ChannelDictation(voiceChannel),
        // 应用私有目录（不是缓存目录：系统清缓存不该删掉 198 MB 的模型）；设置里可删除。
        local: SherpaVoiceModel(Directory('${dataDir.path}/voice-model/zipformer-bilingual-zh-en-2023-02-20')),
        cloud: DeepSeekCloudSpeech(),
      ),
      vault: vault,
      network: network,
      schema: schema,
    );
  }
}

/// 生产：挂载层异步准备好的服务（app/boot.dart，准备好之前读它会抛错，挂载层先判断）；测试在 ProviderScope 里覆盖。
final servicesProvider = Provider<AppServices>((ref) => ref.watch(orkestServicesBootProvider).requireValue);
