// 与布局无关的导航状态（F044 NFR-007，design §6「自适应布局」）：(当前面, 每个面的选中项, 每个面的滚动位置, 各输入框
// 草稿)。单栏只是「只显示列表或只显示详情」，双栏同时显示两者；改窗口尺寸只换呈现，不动这份状态。打开的弹层挂在根导航上，
// 换布局时原样留着（底部弹层按新几何重新贴栏）。整份状态可序列化，供 `RestorationMixin` 在 Activity 重建后恢复。
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../navigation.dart';

/// 一个面的选中项（详情栏里显示的东西）。
sealed class NavSelection {
  const NavSelection();

  /// 稳定身份（同一身份 = 同一个详情，换布局时详情的状态跟着走）。
  String get id;

  /// 列表里对应那一行的 key 值（双栏下滚到它、标出当前项）；没有时为 null。
  String? get rowKey;

  Map<String, Object?> toJson();

  static NavSelection? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = raw.cast<String, Object?>();
    String? s(String k) => j[k] as String?;
    return switch (j['k']) {
      'room' when s('roomId') != null => RoomSelection(s('roomId')!, title: s('title') ?? '', notice: s('notice'), rowKey: s('rowKey')),
      'dsh' when s('sessionId') != null => DshSelection(s('sessionId')!, title: s('title') ?? '', rowKey: s('rowKey')),
      'inbox' when s('itemId') != null => InboxSelection(s('itemId')!, answer: j['answer'] == true),
      // 深拷贝成 JSON 形状：恢复数据里的嵌套 Map 是 Map<Object?, Object?>，DTO 读字段时要 Map<String, Object?>。
      'project' when j['project'] is Map => ProjectSelection((jsonDecode(jsonEncode(j['project'])) as Map).cast<String, Object?>()),
      'executor' when s('key') != null => ExecutorSelection(s('key')!),
      _ => null,
    };
  }
}

/// 任务的主 Room 或会话面的一个 Orkest 会话。
class RoomSelection extends NavSelection {
  const RoomSelection(this.roomId, {this.title = '', this.notice, this.rowKey, this.firstMessage});
  final String roomId;
  final String title;

  /// 进来时要写明的原因（如「首派未发出：…」）。
  final String? notice;

  /// 从新建页刚发出的第一句（Orkest BUG-20261206002）：Room 就地换上、不滑入，这句先以你的气泡显示，Host 的消息到了换成
  /// 正式那条。只在这一次过场里有，不进恢复数据（重建后 Room 里已有正式消息）。
  final String? firstMessage;
  @override
  final String? rowKey;
  @override
  String get id => 'room:$roomId';
  @override
  Map<String, Object?> toJson() => {'k': 'room', 'roomId': roomId, 'title': title, 'notice': ?notice, 'rowKey': ?rowKey};
}

/// 会话面的一个 dsh 会话。
class DshSelection extends NavSelection {
  const DshSelection(this.sessionId, {this.title = '', this.rowKey});
  final String sessionId;
  final String title;
  @override
  final String? rowKey;
  @override
  String get id => 'dsh:$sessionId';
  @override
  Map<String, Object?> toJson() => {'k': 'dsh', 'sessionId': sessionId, 'title': title, 'rowKey': ?rowKey};
}

/// 收件箱的一条审批（[answer] = false）或提问（true）。
class InboxSelection extends NavSelection {
  const InboxSelection(this.itemId, {this.answer = false});
  final String itemId;
  final bool answer;
  @override
  String get id => 'inbox:$itemId';
  @override
  String? get rowKey => itemId;
  @override
  Map<String, Object?> toJson() => {'k': 'inbox', 'itemId': itemId, 'answer': answer};
}

/// 项目面的一个项目（存整行，Activity 重建后不用等列表回来就能开详情）。
class ProjectSelection extends NavSelection {
  const ProjectSelection(this.project);
  final Map<String, Object?> project;
  String get projectId => project['project_id'] as String? ?? '';
  @override
  String get id => 'project:$projectId';
  @override
  String? get rowKey => 'project-$projectId';
  @override
  Map<String, Object?> toJson() => {'k': 'project', 'project': project};
}

/// 运行时面的一个执行器。
class ExecutorSelection extends NavSelection {
  const ExecutorSelection(this.key);
  final String key;
  @override
  String get id => 'executor:$key';
  @override
  String? get rowKey => 'exec-$key';
  @override
  Map<String, Object?> toJson() => {'k': 'executor', 'key': key};
}

/// 导航状态。结构变化（面、选中项）通知监听者；滚动与草稿只通知 [persist]（不重建界面，只让恢复数据跟上）。
class NavState extends ChangeNotifier {
  NavState({this._surface = Surface.inbox});

  Surface _surface;
  final Map<Surface, NavSelection> _selected = {};
  final Map<Surface, double> _scroll = {};
  final Map<String, String> _drafts = {};
  final Map<Surface, SurfaceScrollController> _controllers = {};

  /// 恢复数据要更新（任何字段变了）。
  final Signal persist = Signal();

  Surface get surface => _surface;
  set surface(Surface s) {
    if (s == _surface) return;
    _surface = s;
    _changed();
  }

  NavSelection? selectionOf(Surface s) => _selected[s];
  NavSelection? get current => _selected[_surface];

  /// 选中 [s] 面的 [sel]，并切到这个面。
  void select(Surface s, NavSelection sel) {
    _surface = s;
    _selected[s] = sel;
    _changed();
  }

  /// 清掉 [s] 面的选中项（单栏从详情返回列表）。
  void clear(Surface s) {
    if (_selected.remove(s) == null) return;
    _changed();
  }

  /// 输入框草稿（key 由各页自定，如 `room:<roomId>`、`answer:<itemId>/<题号>`）。
  String draftOf(String key) => _drafts[key] ?? '';
  void setDraft(String key, String value) {
    if ((_drafts[key] ?? '') == value) return;
    if (value.isEmpty) {
      _drafts.remove(key);
    } else {
      _drafts[key] = value;
    }
    _persist();
  }

  double scrollOf(Surface s) => _scroll[s] ?? 0;

  /// [s] 面列表的滚动控制器（列表重建、换布局、Activity 重建后都回到记下的位置）。
  SurfaceScrollController scrollControllerOf(Surface s) => _controllers.putIfAbsent(s, () => SurfaceScrollController._(this, s));

  void _recordScroll(Surface s, double pixels) {
    if (_scroll[s] == pixels) return;
    _scroll[s] = pixels;
    _persist();
  }

  void _changed() {
    notifyListeners();
    _persist();
  }

  void _persist() => persist.fire();

  Map<String, Object?> toJson() => {
        'surface': _surface.name,
        'selected': {for (final e in _selected.entries) e.key.name: e.value.toJson()},
        'scroll': {for (final e in _scroll.entries) e.key.name: e.value},
        'drafts': Map<String, Object?>.of(_drafts),
      };

  /// 用恢复数据覆盖当前状态（Activity 重建后）。读不懂的字段丢掉，不抛错。
  void restore(Object? raw) {
    if (raw is! Map) return;
    final j = raw.cast<String, Object?>();
    Surface? surfaceNamed(Object? n) => Surface.values.where((s) => s.name == n).firstOrNull;
    _surface = surfaceNamed(j['surface']) ?? _surface;
    _selected.clear();
    for (final e in ((j['selected'] as Map?) ?? const {}).entries) {
      final s = surfaceNamed(e.key);
      final sel = NavSelection.fromJson(e.value);
      if (s != null && sel != null) _selected[s] = sel;
    }
    _scroll.clear();
    for (final e in ((j['scroll'] as Map?) ?? const {}).entries) {
      final s = surfaceNamed(e.key);
      if (s != null && e.value is num) _scroll[s] = (e.value as num).toDouble();
    }
    _drafts
      ..clear()
      ..addAll({for (final e in ((j['drafts'] as Map?) ?? const {}).entries) if (e.value is String) '${e.key}': e.value as String});
    for (final c in _controllers.values) {
      c._pending = null;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    persist.dispose();
    super.dispose();
  }
}

/// 只用来「通知一下」的 ChangeNotifier。
class Signal extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// 一个面的列表滚动控制器：新建的滚动位置从记下的位置开始；内容还没长到那么长（Activity 重建后列表还在读取）时，
/// 等内容够长再跳过去（[SurfaceScroll] 负责）。
class SurfaceScrollController extends ScrollController {
  SurfaceScrollController._(this._nav, this.surface) : super(keepScrollOffset: false) {
    addListener(_onScroll);
  }

  final NavState _nav;
  final Surface surface;
  double? _pending;

  @override
  double get initialScrollOffset => _nav.scrollOf(surface);

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) {
    if (oldPosition == null && _nav.scrollOf(surface) > 0) _pending = _nav.scrollOf(surface);
    return super.createScrollPosition(physics, context, oldPosition);
  }

  void _onScroll() {
    if (_pending != null || positions.length != 1) return;
    _nav._recordScroll(surface, position.pixels);
  }

  /// 内容尺寸变了：还有没跳到的位置且内容已够长就跳过去。
  void _onMetrics(ScrollMetrics m) {
    final target = _pending;
    if (target == null || positions.length != 1) return;
    // 内容还不够长时，新位置虽然一开始就在 target，也会被回弹到末尾：一直等到内容够长才算恢复完成。
    if (m.maxScrollExtent < target) return;
    _pending = null;
    if ((m.pixels - target).abs() >= 0.5) position.jumpTo(target);
  }
}

/// 包住一个面的列表：把 [NavState] 里这个面的滚动控制器作为 PrimaryScrollController 交给列表，并转发内容尺寸变化。
class SurfaceScroll extends StatelessWidget {
  const SurfaceScroll({super.key, required this.controller, required this.child});
  final SurfaceScrollController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollNotification>(
        onNotification: (n) {
          // 用户自己拖动了：不再跳到记下的位置。
          if (n is ScrollStartNotification && n.dragDetails != null && n.depth == 0) controller._pending = null;
          return false;
        },
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: (n) {
            if (n.depth == 0) controller._onMetrics(n.metrics);
            return false;
          },
          child: PrimaryScrollController(controller: controller, child: child),
        ),
      );
}

// ---------------------------------------------------------------- 外屏接续（FR-019、NFR-007）

/// 外屏停在哪里（开盖后主屏打开它）：一个会话（任务的主 Room / 独立会话）、一个 dsh 会话，或下钻的一件事（审批 / 提问）。
/// [chosen] = 用户在外屏上翻到 / 点开过它；外屏刚出现时自动停在第一张卡上不算——那时主屏若已有打开的详情，开盖回到它。
sealed class CoverTarget {
  const CoverTarget({required this.chosen});
  final bool chosen;
}

/// Orkest 会话（[task] = 任务的主 Room，在任务面打开；否则在会话面）。
class CoverRoomTarget extends CoverTarget {
  const CoverRoomTarget(this.roomId, {this.title = '', this.task = true, required super.chosen});
  final String roomId;
  final String title;
  final bool task;
}

/// dsh 会话：开盖时先用最新清单重判，通过才打开对话，不通过打开会话面并提示（DOC-043）。
class CoverDshTarget extends CoverTarget {
  const CoverDshTarget(this.sessionId, {this.title = '', required super.chosen});
  final String sessionId;
  final String title;
}

/// 下钻的一件事：审批 → 审批详情，提问（[answer]）→ 作答页。
class CoverItemTarget extends CoverTarget {
  const CoverItemTarget(this.itemId, {this.answer = false, required super.chosen});
  final String itemId;
  final bool answer;
}

/// 外屏写、主壳读的接续目标（与布局无关，和 [NavState] 一样不随布局重建）。外屏在构建中随翻页改写它，所以不通知监听者：
/// 主壳在离开外屏档后的第一帧读一次（[take]）。
class CoverContinuation {
  CoverTarget? target;

  void Function()? _keepAlive;

  /// 外屏离开时把 dsh 会话清单的租约交过来（开盖重判时清单不必从头再读），主壳重判完调用 [releaseKeepAlive]。
  set keepAlive(void Function()? release) {
    _keepAlive?.call();
    _keepAlive = release;
  }

  void releaseKeepAlive() => keepAlive = null;

  /// 取走（主壳在离开外屏后应用一次）。
  CoverTarget? take() {
    final t = target;
    target = null;
    return t;
  }
}

final coverContinuationProvider = Provider<CoverContinuation>((ref) => CoverContinuation());
