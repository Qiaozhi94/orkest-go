// 归档任务确认弹层的纯模型（F044 T038，spec FR-018，design §2「行菜单」）：移植自 Orkest
// `packages/core-ui/src/client/views/task/wind-down-model.ts`（Orkest commit 50607004）的 `windDownViewOf` /
// `windDownFailureOf`，只取手机用到的「归档」一种动作（关闭任务、结束会话留桌面，spec §3「范围外」）。
// 输入是 Core 的预览（`previewWindDown`）与当前阶段，输出弹层的全部文字与确认键状态。
import '../api/orkest_api.dart';
import '../web_models/format.dart';
import '../web_models/js_compat.dart';
import 'dsh_source.dart';

enum WindDownPhase { preview, stopping, failed }

sealed class WindDownFailure {
  const WindDownFailure(this.text);
  final String text;
}

final class StopFailed extends WindDownFailure {
  const StopFailed(this.dispatchId, this.reason, super.text);
  final String dispatchId;
  final String reason;
}

final class ScopeChanged extends WindDownFailure {
  const ScopeChanged() : super('在跑的成员或待确认推荐有变化：已重新列出，请再确认一次');
}

final class OtherFailure extends WindDownFailure {
  const OtherFailure(super.text);
}

/// web `windDownFailureOf`：停不下来写明成员与原因；在飞集合变了要重新预览；其余原样给文案。
WindDownFailure windDownFailureOf(RowRefused r) => switch (r.code) {
      'stop_failed' => StopFailed(r.dispatchId ?? '', r.reason ?? r.message, r.message),
      'scope_changed' => const ScopeChanged(),
      _ => OtherFailure(r.message),
    };

const _modeLabels = {'discuss': '讨论', 'implement': '实现', 'verify': '检视', 'execute': '执行', 'plan': '规划', 'rework': '返工', 'research': '调研'};

const _archiveKeep = ['从任务列表与会话面「任务」分类移出；打开「已归档」可见，可恢复到归档前的状态', '消息、派工、执行与产出都保留'];

class WindDownMember {
  const WindDownMember({required this.id, required this.label, required this.mode, required this.note, required this.state});
  final String id;
  final String label;
  final String mode;
  final String note;

  /// `running` / `handing_off` / `unstoppable` / `unknown` / `stopping` / `stopped` / `stop_failed`。
  final String state;
  bool get warn => state == 'stop_failed' || state == 'unstoppable' || state == 'unknown';
}

class WindDownConfirm {
  const WindDownConfirm(this.label, {required this.disabled, required this.danger, this.title});
  final String label;
  final bool disabled;
  final bool danger;

  /// 置灰时的原因。
  final String? title;
}

class WindDownView {
  const WindDownView({required this.kind, required this.title, required this.lead, required this.members, required this.voids, required this.keep, this.failed, required this.confirm});
  final String kind;
  final String title;
  final String lead;
  final List<WindDownMember> members;
  final List<String> voids;
  final List<String> keep;
  final String? failed;
  final WindDownConfirm confirm;
}

bool _isUnknown(InFlightItem m) => !m.stoppable && (m.reason ?? '').startsWith('状态未知');

WindDownMember _member(InFlightItem m, int now, WindDownPhase phase, WindDownFailure? failure) {
  final mode = m.mode == null ? '—' : _modeLabels[m.mode] ?? '—';
  WindDownMember row(String state, String note) => WindDownMember(id: m.dispatchId, label: m.combo, mode: mode, note: note, state: state);
  if (phase == WindDownPhase.failed && failure is StopFailed) {
    return failure.dispatchId == m.dispatchId ? row('stop_failed', '停不下来：${failure.reason}') : row('stopped', '已停止');
  }
  if (phase == WindDownPhase.stopping) return row('stopping', m.phase == 'handing_off' ? '等它交给执行器后停止…' : '正在停止…');
  if (m.phase == 'handing_off') return row('handing_off', '正在交给执行器：交出去后再停');
  if (_isUnknown(m)) return row('unknown', m.reason ?? '状态未知：先重新探测或放弃');
  if (!m.stoppable) return row('unstoppable', '${m.combo} 不支持停止：等它跑完再关');
  final since = jsDateParse(m.since) ?? now;
  return row('running', '已运行 ${elapsedText(now - since)}');
}

/// web `windDownViewOf`（action = `archive`）。
WindDownView windDownViewOf({required String name, required WindDownPreview preview, required int now, WindDownPhase phase = WindDownPhase.preview, WindDownFailure? failure}) {
  final running = preview.inFlight;
  final members = [for (final m in running) _member(m, now, phase, failure)];
  final blocked = running.where((m) => !m.stoppable).firstOrNull;
  final voids = [
    if (preview.proposals.isNotEmpty) '${preview.proposals.length} 条待确认推荐',
    if (preview.schedules.isNotEmpty) '${preview.schedules.length} 条排期派工',
  ];
  final failed = phase == WindDownPhase.failed;
  final stopFailed = failed && failure is StopFailed ? failure : null;
  final blockedTitle = blocked == null ? null : (_isUnknown(blocked) ? (blocked.reason ?? '') : '${blocked.combo} 不支持停止：等它跑完再关');
  return WindDownView(
    kind: running.isNotEmpty ? '归档任务 · 先停再关' : '归档任务',
    title: '归档任务 $name？',
    lead: running.isNotEmpty ? '${running.length} 位成员还在跑：确认后先逐个停止，全部停下才归档；在这之前这里不接受新消息与派工。' : '没有成员在跑。归档之前再确认一次。',
    members: members,
    voids: failed ? const [] : (voids.isNotEmpty ? voids : const ['没有待确认推荐与排期派工']),
    keep: failed ? const [] : _archiveKeep,
    failed: failed && failure != null ? (stopFailed == null ? failure.text : '${stopFailed.text}。没有归档，任务保持进行中；已停下的成员保持停止。') : null,
    confirm: failed
        ? const WindDownConfirm('知道了', disabled: false, danger: false)
        : phase == WindDownPhase.stopping
            ? const WindDownConfirm('正在停止…', disabled: true, danger: false)
            : WindDownConfirm(running.isNotEmpty ? '停止并归档' : '归档', disabled: blocked != null, danger: running.isNotEmpty && blocked == null, title: blockedTitle),
  );
}
