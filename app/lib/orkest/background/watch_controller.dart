// 后台守候（F044 T022，FR-009 / NFR-006，AG-12 / AG-14；design §2 接缝 ④ ⑤、「后台守候（P3）」）。
//
// - 开关在设置里（AG-12），记在本机偏好；守候通知没有「停止」按钮，关闭只经这个开关。
// - 开启 = 领一份 `watch` 租约（前台服务随之起来），关闭 = 释放；服务实例被系统销毁时租约被收回，回到前台再重领。
// - 守候期间当前 Host 槽的连接与 `watchActionInbox` 流照常保持；提醒经 [ReminderAggregator] 汇总：新出现的「需处理」发通知
//   （完整版 + 锁屏公开版本），消失的撤下；常驻通知显示「N 件事等你」（实时活动，只有计数）。
// - 通知上的「允许本次 / 拒绝」只给普通审批，设备锁着时不处理；回应经收件箱模型走 `action_policy`（写操作唯一出口），
//   结果写回通知。红线审批、提问、推荐只能点开进 App。
// - 没有守候时，App 进入后台（过 2 s 宽限，竖折叠开合换屏的 paused → resumed 不算）就挂起当前槽：后台不留任何连接。
// - 不使用 FCM / 第三方推送，不上报在场、不写已读。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/services.dart';
import '../state/current_host.dart';
import '../state/host_registry.dart';
import '../state/inbox.dart';
import 'leases.dart';
import 'reminders.dart';
import 'watch_platform.dart';

class WatchController extends ChangeNotifier {
  WatchController({required this.services, required this.current, this.backgroundGrace = const Duration(seconds: 2)}) {
    leases = ServiceLeaseRegistry(services.watch, content: _ongoing);
    _eventSub = services.watch.events.listen(_onEvent);
    current.addListener(_onCurrent);
  }

  final AppServices services;
  final CurrentHost current;

  /// 进入后台多久之后挂起连接（竖折叠开合换显示器时 paused 后紧跟 resumed，不算后台）。
  final Duration backgroundGrace;

  late final ServiceLeaseRegistry leases;
  late final StreamSubscription<WatchEvent> _eventSub;

  WatchPlatform get platform => services.watch;

  static const prefsKey = 'watch';

  bool _enabled = false;
  bool _live = true;
  bool _busy = false;
  String? _problem;
  ServiceLease? _lease;
  DateTime? _leasedAt;

  /// 刚领到就被收回的次数（服务一起来就被系统停掉时不无限重试）。
  int _quickRevokes = 0;
  ReminderAggregator? _agg;
  InboxModel? _boundInbox;
  final Set<String> _settledTags = {};
  OngoingContent? _lastOngoing;
  bool _backgrounded = false;
  Timer? _suspendTimer;
  HostSlot? _suspendedSlot;
  bool _disposed = false;

  /// 用户的开关（记在本机）。
  bool get enabled => _enabled;

  /// 常驻通知是否显示「N 件事等你」。
  bool get liveActivity => _live;

  /// 守候的前台服务正在跑（持有租约）。
  bool get active => _lease != null;
  bool get busy => _busy;

  /// 开不起来或被中断时给用户看的原因。
  String? get problem => _problem;

  /// 系统是否把 App 排除在电池优化之外；null = 读不到或守候没开。
  /// false 时手机休眠（Doze）会断网；HyperOS 还会把后台的 App 整个冻住且可能不再解冻，
  /// 提醒要等打开 App 才到（Orkest BUG-20261204001）。小米上「无限制」与排除是同一件事。
  bool? get batteryExempt => _batteryExempt;
  bool? _batteryExempt;

  /// 手机厂商（见 [WatchPlatform.vendor]），给提示用。
  String? get vendor => _vendor;
  String? _vendor;

  /// 设置页的「允许后台运行」：再弹一次系统对话框，回来后重读。
  Future<void> requestBatteryExempt() => _checkBattery(request: true);

  /// 读电池优化状态；[request] 时若还没排除就弹系统对话框。守候关着不读、不弹（用户 2026-12-04 裁决：只在打开守候时引导）。
  Future<void> _checkBattery({bool request = false}) async {
    if (_disposed) return;
    if (!_enabled) {
      if (_batteryExempt != null) {
        _batteryExempt = null;
        notifyListeners();
      }
      return;
    }
    var v = await platform.batteryExempt();
    if (v == false) _vendor ??= await platform.vendor();
    if (request && v == false) {
      await platform.requestBatteryExempt();
      v = await platform.batteryExempt();
    }
    if (_disposed || v == _batteryExempt) return;
    _batteryExempt = v;
    notifyListeners();
  }

  /// 「N 件事等你」：提醒汇总器各来源之和。
  int get count => _agg?.count ?? 0;

  ReminderAggregator? get aggregator => _agg;

  /// 当前槽是否因「后台且没开守候」被挂起。
  bool get connectionSuspended => _suspendedSlot != null && _suspendedSlot!.suspended;

  // ---------------------------------------------------------------- 开关

  Future<void> load() async {
    // 上一个进程留下的提醒通知：按钮已经接不上了，撤掉（常驻通知随服务实例一起没了）。
    try {
      await platform.cancelAll();
    } on Object {
      // 平台侧不可用（如测试环境）：不影响守候本身。
    }
    final raw = await services.prefs.read(prefsKey);
    if (_disposed) return;
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map<String, Object?>;
        _enabled = j['enabled'] == true;
        _live = j['live'] != false;
      } on Object {
        _enabled = false;
      }
    }
    notifyListeners();
    if (_enabled) {
      await _guarded(_engage);
      await _checkBattery();
    }
  }

  Future<void> _save() => services.prefs.write(prefsKey, jsonEncode({'enabled': _enabled, 'live': _live}));

  Future<void> setEnabled(bool on) async {
    if (_busy || on == _enabled) return;
    if (on) {
      final ok = await _guarded(_engage);
      if (!ok) return;
      _enabled = true;
      await _save();
      notifyListeners();
      await _checkBattery(request: true);
      return;
    } else {
      _enabled = false;
      _problem = null;
      _batteryExempt = null;
      await _guarded(() async {
        await _disengage();
        return true;
      });
    }
    await _save();
    notifyListeners();
  }

  Future<void> setLiveActivity(bool on) async {
    if (on == _live) return;
    _live = on;
    await _save();
    _onCount();
    notifyListeners();
  }

  Future<bool> _guarded(Future<bool> Function() f) async {
    _busy = true;
    notifyListeners();
    try {
      return await f();
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> _engage() async {
    if (_lease != null) return true;
    if (!await platform.ensureNotificationPermission()) {
      _problem = '没有通知权限：请在系统设置里允许 Orkest Go 发通知，再打开守候';
      return false;
    }
    final ServiceLease lease;
    try {
      lease = await leases.acquire('watch');
    } on WatchStartFailed catch (e) {
      _problem = '守候没能启动：${e.message}';
      return false;
    }
    if (_disposed) {
      await leases.release(lease);
      return false;
    }
    _lease = lease;
    _leasedAt = services.clock();
    _problem = null;
    unawaited(lease.revoked.then((_) => _onRevoked(lease)));
    _agg ??= ReminderAggregator(onNew: _onNew, onGone: _onGone)..addListener(_onCount);
    _bindSource();
    _lastOngoing = null;
    _onCount();
    _applyBackground();
    return true;
  }

  Future<void> _disengage() async {
    final lease = _lease;
    _lease = null;
    final agg = _agg;
    _agg = null;
    _boundInbox = null;
    if (agg != null) {
      agg.removeListener(_onCount);
      agg.dispose();
    }
    _settledTags.clear();
    try {
      await platform.cancelAll();
    } finally {
      if (lease != null) await leases.release(lease);
      _applyBackground();
    }
  }

  /// 服务实例被系统销毁、租约被收回：在前台就重领一份；在后台不许重启前台服务，先停下（连接随之挂起），回到前台再恢复。
  void _onRevoked(ServiceLease lease) {
    if (_disposed || !identical(_lease, lease)) return;
    _lease = null;
    final at = _leasedAt;
    final quick = at != null && services.clock().difference(at) < const Duration(seconds: 10);
    _quickRevokes = quick ? _quickRevokes + 1 : 0;
    if (_enabled && _quickRevokes >= 2) {
      _problem = '守候一启动就被系统停止：请检查 Orkest Go 的通知与后台运行权限，再重新打开守候';
    } else if (_enabled && !_backgrounded && !_busy) {
      unawaited(_guarded(_engage));
    } else if (_enabled) {
      _problem = '守候被系统中断，回到 App 后恢复';
    }
    _applyBackground();
    notifyListeners();
  }

  // ---------------------------------------------------------------- 提醒

  void _onCurrent() {
    if (_disposed) return;
    if (_agg != null) _bindSource();
    _applyBackground();
  }

  void _bindSource() {
    final inbox = current.inbox;
    if (identical(inbox, _boundInbox)) return;
    _boundInbox = inbox;
    final slot = current.slot;
    _agg?.setSources([
      if (inbox != null && slot != null) InboxReminderSource(inbox, hostId: slot.profile.hostId, hostName: slot.profile.name),
    ]);
  }

  /// 常驻通知只有一条「Orkest Go · 正在运行中」（与 dsh-go 的远程连接服务共用，ATELIER PATCH 19，用户 2026-12-04）；
  /// 实时活动开着且有待办时正文带上计数。锁屏公开版本同一句：只有计数（FR-009）。
  OngoingContent _ongoing() {
    final n = count;
    final text = _live && n > 0 ? '正在运行中 · $n 件事等你' : '正在运行中';
    return OngoingContent(title: 'Orkest Go', text: text, publicText: text);
  }

  void _onCount() {
    final lease = _lease;
    if (lease == null || _disposed) return;
    final c = _ongoing();
    if (c == _lastOngoing) return;
    _lastOngoing = c;
    unawaited(platform.updateService(lease.generation, c));
    notifyListeners();
  }

  void _onNew(String tag, ReminderSource source, Reminder r) {
    _settledTags.remove(tag);
    unawaited(platform.post(NoticePost(
      tag: tag,
      title: r.title,
      body: r.body,
      publicText: r.publicNotice.text,
      link: r.link,
      buttons: switch (r.kind) {
        ReminderKind.approval => const [NoticeButton('deny', '拒绝'), NoticeButton('allow', '允许本次')],
        ReminderKind.redLineApproval => const [NoticeButton('open', '打开处理')],
        _ => const [],
      },
    )));
  }

  void _onGone(String tag) {
    // 在通知上回应过的：结果已写回通知、平台侧过几秒自己撤掉，这里不抢先撤。
    if (_settledTags.remove(tag)) return;
    unawaited(platform.cancel(tag));
  }

  void _onEvent(WatchEvent e) {
    if (e is NoticeTapped) unawaited(_onTapped(e));
  }

  Future<void> _onTapped(NoticeTapped e) async {
    if (e.button != 'allow' && e.button != 'deny') return;
    // 设备锁着：一个请求都不发（Android 12+ 由系统先要求解锁，更早的版本由平台侧挡；这里再挡一道）。
    if (!e.unlocked) return;
    final hit = _agg?.lookup(e.tag);
    if (hit == null) {
      _settledTags.add(e.tag);
      await platform.settle(e.tag, '这条已处理');
      return;
    }
    final (source, r) = hit;
    if (r.kind != ReminderKind.approval) {
      await platform.settle(e.tag, '请在 App 里处理');
      return;
    }
    _settledTags.add(e.tag);
    await platform.settle(e.tag, '发送中…');
    final out = await source.answer(r.sourceKey, allow: e.button == 'allow');
    await platform.settle(e.tag, out.text);
  }

  // ---------------------------------------------------------------- 后台连接

  /// App 生命周期（`OrkestGoApp` 转来）。
  void onLifecycle(AppLifecycleState s) {
    if (_disposed) return;
    switch (s) {
      case AppLifecycleState.paused || AppLifecycleState.detached:
        _backgrounded = true;
      case AppLifecycleState.resumed:
        _backgrounded = false;
        // 系统对话框 / 设置页回来：重读电池优化状态。
        unawaited(_checkBattery());
        if (_enabled && _lease == null && !_busy) {
          _quickRevokes = 0;
          unawaited(_guarded(_engage));
        }
      default:
        return;
    }
    _applyBackground();
  }

  void _applyBackground() {
    if (_disposed) return;
    if (!_backgrounded || _lease != null) {
      _suspendTimer?.cancel();
      _suspendTimer = null;
      final s = _suspendedSlot;
      _suspendedSlot = null;
      s?.resume();
      return;
    }
    if (_suspendedSlot != null && identical(_suspendedSlot, current.slot)) return;
    _suspendTimer ??= Timer(backgroundGrace, () {
      _suspendTimer = null;
      if (_disposed || !_backgrounded || _lease != null) return;
      final slot = current.slot;
      if (slot == null) return;
      slot.suspend();
      _suspendedSlot = slot;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _suspendTimer?.cancel();
    current.removeListener(_onCurrent);
    unawaited(_eventSub.cancel());
    final agg = _agg;
    _agg = null;
    agg?.dispose();
    unawaited(leases.dispose());
    super.dispose();
  }
}

final watchProvider = Provider<WatchController>((ref) {
  final c = WatchController(services: ref.watch(servicesProvider), current: ref.watch(currentHostProvider));
  unawaited(c.load());
  ref.onDispose(c.dispose);
  return c;
});
