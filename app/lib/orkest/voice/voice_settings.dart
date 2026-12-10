// 语音设置（AG-12，FR-011，NFR-004）：识别方式（四档，存本机偏好，不是秘密）与 DeepSeek API Key（只存安全存储的 App 级分区，
// 只用于云端识别；界面上只显示「已保存 / 未填」，从不回显）。
import 'package:flutter/foundation.dart';

import '../app/services.dart' show KeyValueStore;
import '../security/vault.dart';
import 'voice_seams.dart';

/// 界面上的四档名（交互稿 AG-12）。
const voiceModeLabels = {VoiceMode.auto: '自动', VoiceMode.system: '系统听写', VoiceMode.local: '本机模型', VoiceMode.cloud: '云端'};

/// 每档的说明（设置页「识别方式」下的小字）。
const voiceModeHints = {
  VoiceMode.auto: '自动：本机模型就绪用模型，否则系统听写',
  VoiceMode.system: '系统听写（需要手机自带或谷歌的语音服务）',
  VoiceMode.local: '本机模型（离线，首次使用前下载）',
  VoiceMode.cloud: 'DeepSeek 云端（整段上传，用你填的 API Key）',
};

class VoiceSettings extends ChangeNotifier {
  VoiceSettings({required this._prefs, required this._vault});

  final KeyValueStore _prefs;
  final Vault _vault;
  static const _modeKey = 'voice_mode';

  VoiceMode _mode = VoiceMode.auto;
  bool _hasKey = false;
  Future<void>? _loading;

  VoiceMode get mode => _mode;

  /// 已保存 DeepSeek API Key（不读出它本身）。
  bool get hasKey => _hasKey;

  /// 读一次本机偏好与 Key 是否存在；重复调用复用同一次。
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final saved = await _prefs.read(_modeKey);
    _mode = VoiceMode.values.where((m) => m.name == saved).firstOrNull ?? VoiceMode.auto;
    _hasKey = ((await _vault.readApp(AppSecretKeys.deepSeekApiKey)) ?? '').isNotEmpty;
    notifyListeners();
  }

  Future<void> setMode(VoiceMode mode) async {
    await load();
    _mode = mode;
    notifyListeners();
    await _prefs.write(_modeKey, mode.name);
  }

  /// 保存 Key（去掉首尾空白；空串等于删除）。
  Future<void> saveKey(String key) async {
    await load();
    final k = key.trim();
    if (k.isEmpty) return deleteKey();
    await _vault.writeApp(AppSecretKeys.deepSeekApiKey, k);
    _hasKey = true;
    notifyListeners();
  }

  Future<void> deleteKey() async {
    await load();
    await _vault.deleteApp(AppSecretKeys.deepSeekApiKey);
    _hasKey = false;
    notifyListeners();
  }

  /// 只给云端识别用：发请求前现读。
  Future<String?> readKey() async {
    final k = (await _vault.readApp(AppSecretKeys.deepSeekApiKey))?.trim();
    return (k == null || k.isEmpty) ? null : k;
  }
}
