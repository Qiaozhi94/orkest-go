// 守候的平台侧（F044 T022，FR-009，design §2 接缝 ⑤）：前台服务、本地通知、通知动作、深链与桌面快捷方式。
//
// 生产走 MainActivity 引擎上的 `orkest_go/watch` 通道（Kotlin `background/WatchPlugin.kt`）；测试用 [MemoryWatchPlatform]
// 记下每次调用并能模拟系统事件（服务实例被销毁、点通知动作、点通知 / 快捷方式）。前台服务的类型与权限只在 Android 清单与
// Kotlin 常量表各一处（`ServiceTypes.kt`），Dart 侧不声明。
import 'dart:async';

import 'package:flutter/services.dart';

import '../../runtime/runtime_bridge.dart';

/// 常驻通知（守候中 / 实时活动「N 件事等你」）的内容。[publicText] 是锁屏公开版本（只有计数，FR-009）。
class OngoingContent {
  const OngoingContent({required this.title, required this.text, required this.publicText});
  final String title;
  final String text;
  final String publicText;

  Map<String, Object?> toMap() => {'title': title, 'text': text, 'publicText': publicText};

  @override
  bool operator ==(Object other) => other is OngoingContent && other.title == title && other.text == text && other.publicText == publicText;
  @override
  int get hashCode => Object.hash(title, text, publicText);
  @override
  String toString() => '$title / $text / $publicText';
}

/// 通知上的一个按钮。`allow` / `deny` 是审批的「允许本次 / 拒绝」（平台侧要求设备已解锁）；`open` 只打开 App（深链）。
class NoticeButton {
  const NoticeButton(this.id, this.label);
  final String id;
  final String label;
  Map<String, Object?> toMap() => {'id': id, 'label': label};
}

/// 一条提醒通知。完整版（[title] / [body]）只在解锁后可见；锁屏上只有 [publicText]（类别、成员名、Host 名）。
class NoticePost {
  const NoticePost({
    required this.tag,
    required this.title,
    required this.body,
    required this.publicText,
    required this.link,
    this.buttons = const [],
  });

  /// 「来源 + sourceKey」（接缝 ④）：同一 tag 再发即原地更新。
  final String tag;
  final String title;
  final String body;
  final String publicText;

  /// 点通知直达的深链（`orkestgo://…`，见 `app/links.dart`）。
  final String link;
  final List<NoticeButton> buttons;

  Map<String, Object?> toMap() => {
        'tag': tag,
        'title': title,
        'body': body,
        'publicText': publicText,
        'link': link,
        'buttons': [for (final b in buttons) b.toMap()],
      };
}

sealed class WatchEvent {
  const WatchEvent();
}

/// 前台服务的一个实例被销毁（系统回收、或我们停掉）；[generation] 是该实例启动时带的代次。
final class ServiceDestroyed extends WatchEvent {
  const ServiceDestroyed(this.generation);
  final int generation;
}

/// 用户点了通知上的按钮。[unlocked]：平台侧读到的设备解锁状态（锁着时一律不处理，FR-009）。
final class NoticeTapped extends WatchEvent {
  const NoticeTapped({required this.tag, required this.button, required this.unlocked});
  final String tag;
  final String button;
  final bool unlocked;
}

/// 点了通知正文或桌面快捷方式：要打开的深链。
final class LinkOpened extends WatchEvent {
  const LinkOpened(this.uri);
  final String uri;
}

/// 前台服务起不来（Android 12+ 在后台不许启动前台服务、通知被系统拒绝等）。
class WatchStartFailed implements Exception {
  const WatchStartFailed(this.message);
  final String message;
  @override
  String toString() => 'WatchStartFailed($message)';
}

abstract interface class WatchPlatform {
  Stream<WatchEvent> get events;

  /// 能否发通知（Android 13+ 先弹 POST_NOTIFICATIONS 运行时权限）；用户拒绝或在系统里关了通知返回 false。
  Future<bool> ensureNotificationPermission();

  /// 启动前台服务的一个新实例，带代次 [generation]；起不来抛 [WatchStartFailed]。
  Future<void> startService(int generation, OngoingContent content);

  /// 更新常驻通知（只对代次相同的实例生效）。
  Future<void> updateService(int generation, OngoingContent content);

  /// 停掉代次为 [generation] 的实例；当前实例不是这一代则什么都不做（旧代次的收回不影响新实例）。
  Future<void> stopService(int generation);

  Future<void> post(NoticePost post);

  /// 把动作结果写回通知（去掉按钮，过几秒自动消失）。
  Future<void> settle(String tag, String text);

  Future<void> cancel(String tag);

  /// 撤下全部提醒通知（不动常驻通知）。
  Future<void> cancelAll();

  /// 冷启动时带进来的深链（点通知 / 快捷方式把 App 拉起来）；取一次即清。
  Future<String?> takeLaunchLink();

  /// 系统是否把 App 排除在电池优化之外（Doze 里也能联网）；读不到（非 Android、无原生侧）为 null。
  Future<bool?> batteryExempt();

  /// 弹系统的「允许后台运行」对话框（打不开时退到最接近的设置页）。结果以之后再读 [batteryExempt] 为准。
  /// 小米 / HyperOS 上这个请求打开的是安全中心的应用耗电详情页，省电策略选「无限制」才算排除。
  Future<void> requestBatteryExempt();

  /// 手机厂商（`xiaomi`、`huawei`…，其余为 null）：用来给出该厂商设置里的叫法。
  Future<String?> vendor();
}

/// 生产：`orkest_go/watch` 通道。
class MethodChannelWatchPlatform implements WatchPlatform {
  MethodChannelWatchPlatform() {
    _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('orkest_go/watch');
  final _events = StreamController<WatchEvent>.broadcast();

  @override
  Stream<WatchEvent> get events => _events.stream;

  Future<Object?> _onCall(MethodCall call) async {
    final a = (call.arguments as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    switch (call.method) {
      case 'serviceDestroyed':
        _events.add(ServiceDestroyed((a['generation'] as num).toInt()));
      case 'action':
        _events.add(NoticeTapped(tag: a['tag'] as String, button: a['button'] as String, unlocked: a['unlocked'] == true));
      case 'link':
        _events.add(LinkOpened(a['uri'] as String));
    }
    return null;
  }

  @override
  Future<bool> ensureNotificationPermission() async => await _channel.invokeMethod<bool>('permission') ?? false;

  @override
  Future<void> startService(int generation, OngoingContent content) async {
    try {
      await _channel.invokeMethod<void>('start', {'generation': generation, ...content.toMap()});
    } on PlatformException catch (e) {
      throw WatchStartFailed(e.message ?? e.code);
    }
  }

  @override
  Future<void> updateService(int generation, OngoingContent content) =>
      _channel.invokeMethod<void>('update', {'generation': generation, ...content.toMap()});

  @override
  Future<void> stopService(int generation) => _channel.invokeMethod<void>('stop', {'generation': generation});

  @override
  Future<void> post(NoticePost post) => _channel.invokeMethod<void>('post', post.toMap());

  @override
  Future<void> settle(String tag, String text) => _channel.invokeMethod<void>('settle', {'tag': tag, 'text': text});

  @override
  Future<void> cancel(String tag) => _channel.invokeMethod<void>('cancel', {'tag': tag});

  @override
  Future<void> cancelAll() => _channel.invokeMethod<void>('cancelAll');

  @override
  Future<String?> takeLaunchLink() => _channel.invokeMethod<String>('launchLink');

  /// 电池优化：复用 dsh-go 的 `dsh/runtime` 通道（上游 RuntimePlugin 的 `batteryExempt` / `requestBatteryExempt`）。
  final _runtime = RuntimeBridge();

  @override
  Future<bool?> batteryExempt() => _runtime.batteryExempt();

  @override
  Future<void> requestBatteryExempt() async {
    await _runtime.requestBatteryExempt();
  }

  @override
  Future<String?> vendor() async => (await _runtime.backgroundSettings())?.vendor;
}

/// 测试与缺省用：内存里模拟一台手机的服务与通知栏，记下全部调用。
class MemoryWatchPlatform implements WatchPlatform {
  final _events = StreamController<WatchEvent>.broadcast(sync: true);

  /// 正在跑的服务实例的代次；null = 没有服务。
  int? runningGeneration;
  OngoingContent? ongoing;
  final List<int> started = [];
  final List<int> stopRequests = [];
  final Map<String, NoticePost> shown = {};
  final List<NoticePost> posted = [];
  final Map<String, String> settled = {};
  final List<String> cancelled = [];

  bool permission = true;
  int permissionRequests = 0;

  /// 电池优化：null = 读不到；[grantOnRequest] 为真时，下一次请求后视为已允许（用户在系统对话框里点了允许）。
  bool? exempt = true;
  bool grantOnRequest = false;
  int exemptRequests = 0;
  String? vendorName;

  @override
  Future<String?> vendor() async => vendorName;

  @override
  Future<bool?> batteryExempt() async => exempt;

  @override
  Future<void> requestBatteryExempt() async {
    exemptRequests++;
    if (grantOnRequest) exempt = true;
  }

  /// 下一次 [startService] 抛 [WatchStartFailed]（模拟后台不许启动）。
  bool failNextStart = false;
  String? launchLink;

  @override
  Stream<WatchEvent> get events => _events.stream;

  @override
  Future<bool> ensureNotificationPermission() async {
    permissionRequests++;
    return permission;
  }

  @override
  Future<void> startService(int generation, OngoingContent content) async {
    if (failNextStart) {
      failNextStart = false;
      throw const WatchStartFailed('不许启动');
    }
    started.add(generation);
    runningGeneration = generation;
    ongoing = content;
  }

  @override
  Future<void> updateService(int generation, OngoingContent content) async {
    if (runningGeneration == generation) ongoing = content;
  }

  @override
  Future<void> stopService(int generation) async {
    stopRequests.add(generation);
    if (runningGeneration != generation) return;
    runningGeneration = null;
    ongoing = null;
    _events.add(ServiceDestroyed(generation));
  }

  @override
  Future<void> post(NoticePost post) async {
    posted.add(post);
    shown[post.tag] = post;
    settled.remove(post.tag);
  }

  @override
  Future<void> settle(String tag, String text) async {
    settled[tag] = text;
  }

  @override
  Future<void> cancel(String tag) async {
    cancelled.add(tag);
    shown.remove(tag);
  }

  @override
  Future<void> cancelAll() async {
    cancelled.addAll(shown.keys);
    shown.clear();
  }

  @override
  Future<String?> takeLaunchLink() async {
    final l = launchLink;
    launchLink = null;
    return l;
  }

  bool get serviceRunning => runningGeneration != null;

  // ---------------------------------------------------------------- 模拟系统事件

  /// 系统把正在跑的服务实例销毁了（内存回收等）。
  void systemDestroy() {
    final g = runningGeneration;
    if (g == null) return;
    runningGeneration = null;
    ongoing = null;
    _events.add(ServiceDestroyed(g));
  }

  /// 一个迟到的销毁回报（旧实例的 onDestroy 晚于新实例启动）。
  void lateDestroyed(int generation) => _events.add(ServiceDestroyed(generation));

  void tapButton(String tag, String button, {bool unlocked = true}) => _events.add(NoticeTapped(tag: tag, button: button, unlocked: unlocked));

  void openLink(String uri) => _events.add(LinkOpened(uri));
}
