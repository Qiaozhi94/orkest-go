// 「交给谁」的组合目录（Orkest BUG-20261206001）：把 `startOptions` 的组合拆成 执行器 → 模型 → 深度 三层，照 dsh-go 模型弹层
// （`lib/ui/chat/model_sheet.dart`：渠道条 → 模型卡 → 思考深度）的选法，不再把「模型 × 深度」平铺成一长串。
//
// 一个组合 = 执行器 + 模型 + 深度（`effort` 缺省 = 「默认深度」变体，`defaultEffort` 只作提示，BUG-20260929003）。
// 不可选的原因只在这里判：执行器离线 → 作用域审批档不被执行器支持（#57，F052 FR-011）→ 组合自己的可用性（F033 FR-016）。
import '../api/orkest_api.dart';

/// 一个模型的全部深度变体（同执行器、同模型）。
class ComboModel {
  ComboModel(this.executorId, this.model);
  final String executorId;
  final String model;

  /// 深度变体，「默认深度」在前，其余按 Host 给的顺序。
  final List<ComboOption> variants = [];

  /// 执行器报告的当前默认模型（Claude CLI 默认、dsh 所属 profile 的默认；BUG-20261004007 / 20261206003）。
  bool get cliDefault => variants.any((c) => c.cliDefault == true);

  /// 给人看的模型名（执行器给的 `modelLabel`，如「Opus 5.5」「DeepSeek V4.1 Flash」；没有时是模型 id，BUG-20261206003）。
  String get label => variants.map((c) => c.modelLabel).nonNulls.firstOrNull ?? model;

  /// dsh 成员的 provider 显示名（如「OpenCode Go」）；别的执行器没有。
  String? get providerLabel => variants.map((c) => c.providerLabel).nonNulls.firstOrNull;
}

/// 一个执行器（= dsh-go 的渠道）。
class ComboExecutor {
  ComboExecutor(this.executorId, this.name, this.disabledReason);
  final String executorId;
  final String name;

  /// 整个执行器不可选的原因（离线 / 当前审批档不支持）；null = 可选。
  final String? disabledReason;
  final List<ComboModel> models = [];
}

class ComboCatalog {
  ComboCatalog._(this.executors, this._reasons);

  /// [tier]：作用域当前审批档（Room 的档；新建页为将要用的档）；不支持它的执行器整组置灰（#57）。
  factory ComboCatalog.of(List<ComboOption> combos, List<Map<String, Object?>> executors, {String? tier}) {
    final names = {for (final e in executors) e['executorId'] as String: (e['displayName'] as String?) ?? (e['executorId'] as String)};
    final states = {for (final e in executors) e['executorId'] as String: e};
    final groups = <String, ComboExecutor>{};
    final reasons = <String, String?>{};
    for (final c in combos) {
      final id = c.executorId;
      final group = groups.putIfAbsent(id, () => ComboExecutor(id, names[id] ?? _nameFromLabel(c), _executorReason(states[id], c, tier)));
      var model = group.models.where((m) => m.model == c.model).firstOrNull;
      if (model == null) group.models.add(model = ComboModel(id, c.model));
      if (c.effort == null) {
        model.variants.insert(0, c);
      } else {
        model.variants.add(c);
      }
      reasons[c.comboRef] = group.disabledReason ?? _comboReason(c);
    }
    // 默认模型排在各执行器的最前（弹层与新建页预选都先落在它上面，BUG-20261206003）；其余保持 Host 给的顺序。
    for (final g in groups.values) {
      final ordered = [...g.models.where((m) => m.cliDefault), ...g.models.where((m) => !m.cliDefault)];
      g.models
        ..clear()
        ..addAll(ordered);
    }
    return ComboCatalog._(groups.values.toList(), reasons);
  }

  final List<ComboExecutor> executors;
  final Map<String, String?> _reasons;

  bool get isEmpty => executors.isEmpty;

  ComboOption? byRef(String? ref) {
    if (ref == null) return null;
    for (final e in executors) {
      for (final m in e.models) {
        for (final c in m.variants) {
          if (c.comboRef == ref) return c;
        }
      }
    }
    return null;
  }

  ComboExecutor? executorOf(String executorId) => executors.where((e) => e.executorId == executorId).firstOrNull;

  ComboModel? modelOf(ComboOption c) => executorOf(c.executorId)?.models.where((m) => m.model == c.model).firstOrNull;

  /// 置灰原因；null = 可选。不在目录里的组合（如已下线）视为不可选。
  String? disabledReason(ComboOption c) => _reasons.containsKey(c.comboRef) ? _reasons[c.comboRef] : '组合已不在 Host 的清单里';

  bool selectable(ComboOption c) => disabledReason(c) == null;

  /// 点了模型卡：原来的深度新模型也有就沿用，否则取「默认深度」变体，再否则取第一个可选的变体（dsh-go `_pickModel`）。
  ComboOption? pickModel(ComboModel model, {ComboOption? current}) {
    final keep = model.variants.where((c) => c.effort == current?.effort && selectable(c)).firstOrNull;
    if (keep != null) return keep;
    final byDefault = model.variants.where((c) => c.effort == null && selectable(c)).firstOrNull;
    return byDefault ?? model.variants.where(selectable).firstOrNull;
  }

  /// 第一个可选的组合（新建页的预选）。
  ComboOption? get firstSelectable {
    for (final e in executors) {
      for (final m in e.models) {
        final c = pickModel(m);
        if (c != null) return c;
      }
    }
    return null;
  }

  static String? _executorReason(Map<String, Object?>? state, ComboOption c, String? tier) {
    if (state != null && state['state'] == 'offline') return (state['reason'] as String?) ?? '执行器离线';
    if (tier != null && (c.unsupportedTiers?.contains(tier) ?? false)) {
      return (c.unsupportedTierReasons?[tier] as String?) ?? '不支持「${_tierName(tier)}」审批档';
    }
    return null;
  }

  static String? _comboReason(ComboOption c) => switch (c.availability ?? 'available') {
        'available' => null,
        'unknown' => c.reason ?? '状态未知',
        _ => c.reason ?? '执行器离线',
      };

  /// 执行器不在 `executors` 里时（旧 Host）从组合标签取第一段。
  static String _nameFromLabel(ComboOption c) => c.comboLabel.split(' · ').first;
}

String _tierName(String tier) => switch (tier) {
      'strict' => '严格',
      'auto' => '自动',
      _ => '标准',
    };
