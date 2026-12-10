// 移植自 Orkest `packages/core-ui/src/client/views/task/row-menu-model.ts`（Orkest commit 50607004；F033 T027 `FR-009` / `UX-002`，
// F038 FR-002，F011 T028）。
//
// 任务行菜单的条目：置顶 / 打标签…（置灰）/ 重命名 / 归档…（已归档给「恢复」）┃ 删除…（置灰、危险样式）。
// 置顶切换 `pinnedToggleOf` 在 task_rail.dart（web 同在 task-rail-model.ts），这里转出。
// 必须与 test/orkest/fixtures/web/row-menu.json 同步（lockstep）。
import 'task_rail.dart';

export 'task_rail.dart' show PinnedToggle, pinnedToggleOf;

/// 行菜单动作（wire 值同名）。
enum RowMenuAction { pinned, tag, rename, archive, delete }

class RowMenuEntry {
  const RowMenuEntry(this.id, this.label, {this.disabledReason, this.danger, this.separatorBefore});
  final RowMenuAction id;
  final String label;

  /// 置灰项的归属说明（写明归属，不隐藏）；null = 可点。
  final String? disabledReason;
  final bool? danger;

  /// 在它之前画分隔线。
  final bool? separatorBefore;

  Map<String, Object?> toJson() => {
        'id': id.name,
        'label': label,
        'disabledReason': ?disabledReason,
        'danger': ?danger,
        'separatorBefore': ?separatorBefore,
      };
}

/// 置灰项的归属文案（web `ROW_MENU_GREYED`）。
abstract final class RowMenuGreyed {
  static const tag = '后续版本开放';
  static const delete = '暂不支持删除';
}

/// web `rowMenuOf(row)`：[row] 是 `TaskListRow` JSON（只读 `pinned` / `lifecycle`）。
List<RowMenuEntry> rowMenuOf(Map<String, Object?> row) => [
      RowMenuEntry(RowMenuAction.pinned, pinnedToggleOf(row).label),
      const RowMenuEntry(RowMenuAction.tag, '打标签…', disabledReason: RowMenuGreyed.tag),
      const RowMenuEntry(RowMenuAction.rename, '重命名'),
      RowMenuEntry(RowMenuAction.archive, row['lifecycle'] == 'archived' ? '恢复' : '归档…'),
      const RowMenuEntry(RowMenuAction.delete, '删除…', disabledReason: RowMenuGreyed.delete, danger: true, separatorBefore: true),
    ];
