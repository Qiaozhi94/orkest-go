// 本机引擎总开关（Orkest F044 FR-021 / T054；Q-036；ATELIER_PATCHES.md 补丁 7）。
//
// 缺省关：不解压、不安装、不启动内置 Linux 环境与本机 dsh（含「打开 App 时自动启动」与系统回收后的恢复——
// 原生侧只在引擎本来在跑时重建服务，关着时从不启动，也就不会被重建），App 只作远程客户端。
// 开 = 照 dsh-go 安装并启动；首次启动选「本机」即打开。关 = 立刻停掉在跑的本机引擎。
// 读出保存值之前一律按关处理（宁可多拦）；启动时自动拉起要先等 [LocalEngineSwitch.ready]。
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'features.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// PlatformException code when something asks for the local engine while the switch is off.
const localEngineDisabledCode = 'atelier_local_engine_disabled';

const localEngineDisabledMessage = 'Orkest Go 仅连接远程主机';

PlatformException localEngineDisabled() =>
    PlatformException(code: localEngineDisabledCode, message: localEngineDisabledMessage);

class LocalEngineSwitch extends Notifier<bool> {
  static const prefsKey = 'atelier_local_engine_enabled';

  /// The value before anything was saved. Off in the app (FR-021). Upstream tests run
  /// with it on (test/flutter_test_config.dart), so dsh-go's own behaviour stays tested;
  /// Orkest's tests set it back to off. Never assigned in lib/.
  static bool defaultEnabled = false;

  final Completer<void> _loaded = Completer<void>();
  bool _touched = false;

  /// Completes once the saved value has been read (or failed to).
  Future<void> get ready => _loaded.future;

  @override
  bool build() {
    if (!OrkestFeatures.localEngine) {
      if (!_loaded.isCompleted) _loaded.complete();
      return false;
    }
    unawaited(_restore());
    return defaultEnabled;
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(prefsKey);
      if (!_touched) state = saved ?? defaultEnabled;
    } catch (_) {
      // Off stays off.
    } finally {
      if (!_loaded.isCompleted) _loaded.complete();
    }
  }

  /// Turns the switch on or off and saves it. Turning it off is followed by
  /// stopping the running engine (the caller does that: see local_engine_tile.dart).
  Future<void> set(bool enabled) async {
    if (!OrkestFeatures.localEngine) return;
    _touched = true;
    state = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(prefsKey, enabled);
    } catch (_) {}
  }
}

final localEngineEnabledProvider = NotifierProvider<LocalEngineSwitch, bool>(LocalEngineSwitch.new);
