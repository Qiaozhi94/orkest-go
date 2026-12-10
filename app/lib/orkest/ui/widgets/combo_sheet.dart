// 「交给谁」：组合胶囊与选择弹层（Orkest BUG-20261206001）。照 dsh-go 的模型弹层（`lib/ui/chat/model_sheet.dart`）：
//
// ```
//                    ───
//   交给谁                                     (×)
//   (( Claude Code )  Codex   OpenCode   dsh )     执行器条（= dsh-go 的渠道条，只筛选、不改选择）
//   5H:38%(15:40) 7D:82%(11/23 09:00)              该执行器的额度（UX-006）；不可选时是原因
//   ╭───────────────╮  ╭───────────────╮
//   │ Opus 5.5   (✓)│  │ Sonnet 5   ( )│          模型卡：执行器给的人话名字；副行 provider /「默认」或置灰原因
//   ╰───────────────╯  ╰───────────────╯
//   思考深度
//   (( 默认（高） )  低   ( 高 )   最高 )          只列该执行器 + 模型实际有的深度
// ```
//
// 点模型卡立即生效（原深度新模型也有则沿用，否则取「默认深度」变体）；点深度立即生效，滑块落位后弹层自己收起。
// `_ModelCard` / `_CheckMark` 的样子照 dsh-go 同名私有件（MIT，CikeSeven；见 PROVENANCE.md），数据换成组合。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../ui/chat/model_sheet.dart' show effortLabel;
import '../../../ui/common/app_sheet.dart' show showAppSheet;
import '../../../ui/common/pressable.dart';
import '../../../ui/common/segmented_pill.dart';
import '../../../ui/common/sheet_title_bar.dart';
import '../../../ui/theme/app_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../api/orkest_api.dart';
import '../../state/combo_catalog.dart';

/// 深度的说法：显式深度用 dsh-go 的中文名；「默认深度」变体带上 CLI 报告的默认深度。
String effortTextOf(ComboOption c) {
  final e = c.effort;
  if (e != null) return effortLabel(e);
  final d = c.defaultEffort;
  return d == null ? '默认' : '默认（${effortLabel(d)}）';
}

/// 胶囊与输入框占位里的完整说法：`Claude Code · opus · 高`，编号成员带 ` #n`。「默认深度」变体不写深度（`Claude Code · opus`，
/// 同 dsh-go 模型胶囊：只有选了深度才写「· 高」），弹层的深度条里才写「默认（…）」。
String comboTextOf(ComboCatalog catalog, ComboOption c, {int? ordinal}) {
  final name = catalog.executorOf(c.executorId)?.name ?? c.comboLabel.split(' · ').first;
  final model = c.modelLabel ?? c.model;
  final e = c.effort;
  final text = e == null ? '$name · $model' : '$name · $model · ${effortLabel(e)}';
  return ordinal == null ? text : '$text #$ordinal';
}

/// 输入框上方的「交给谁」胶囊：与输入框同一种不透明底（dsh-go `GlassSurface` chrome，BUG-20261206002），不透出正文。
class ComboPill extends StatelessWidget {
  const ComboPill({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return GlassSurface(
      key: const Key('combo-pill'),
      tier: GlassTier.chrome,
      stadium: true,
      onTap: onTap,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: '交给 $label',
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(fontSize: 12.5, color: colors.onSurface, fontWeight: FontWeight.w400),
                ),
              ),
              const SizedBox(width: 2),
              Icon(AppIcons.expand, size: 16, color: colors.onSurfaceVariant),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 打开「交给谁」弹层。[quotaOf]：执行器的额度一行（UX-006 写法）；null 或返回 null 时不写。
Future<void> showComboSheet(
  BuildContext context, {
  required ComboCatalog catalog,
  required String? currentRef,
  required ValueChanged<ComboOption> onSelected,
  String? Function(String executorId)? quotaOf,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (_) => ComboSheet(catalog: catalog, currentRef: currentRef, onSelected: onSelected, quotaOf: quotaOf),
  );
}

class ComboSheet extends StatefulWidget {
  const ComboSheet({super.key, required this.catalog, required this.currentRef, required this.onSelected, this.quotaOf});

  final ComboCatalog catalog;
  final String? currentRef;
  final ValueChanged<ComboOption> onSelected;
  final String? Function(String executorId)? quotaOf;

  @override
  State<ComboSheet> createState() => _ComboSheetState();
}

class _ComboSheetState extends State<ComboSheet> {
  late ComboOption? _current = widget.catalog.byRef(widget.currentRef);

  /// 正在看的执行器；null 跟随当前选择所在的执行器。
  String? _executor;
  Timer? _close;

  @override
  void dispose() {
    _close?.cancel();
    super.dispose();
  }

  void _pickModel(ComboModel model) {
    final next = widget.catalog.pickModel(model, current: _current);
    if (next == null) return;
    setState(() {
      _current = next;
      _executor = model.executorId;
    });
    widget.onSelected(next);
  }

  void _pickEffort(String ref) {
    final next = widget.catalog.byRef(ref);
    if (next == null || !widget.catalog.selectable(next)) return;
    setState(() => _current = next);
    widget.onSelected(next);
    _close?.cancel();
    final settle = AppMotion.reduced(context) ? Duration.zero : AppMotion.standard + const Duration(milliseconds: 120);
    _close = Timer(settle, () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final catalog = widget.catalog;
    const inset = SheetTitleBar.inset;
    final Widget body;
    if (catalog.isEmpty) {
      body = const Padding(padding: EdgeInsets.fromLTRB(inset, 16, inset, 8), child: Text('Host 上还没有可用的执行组合'));
    } else {
      final shownId = _executor ?? _current?.executorId ?? catalog.executors.first.executorId;
      final shown = catalog.executorOf(shownId) ?? catalog.executors.first;
      final model = _current?.executorId == shown.executorId ? catalog.modelOf(_current!) : null;
      final efforts = [for (final c in model?.variants ?? const <ComboOption>[]) if (catalog.selectable(c)) c];
      final note = shown.disabledReason ?? widget.quotaOf?.call(shown.executorId);
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        if (catalog.executors.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: _ExecutorBar(executors: catalog.executors, shown: shown.executorId, onChanged: (id) => setState(() => _executor = id)),
          )
        else
          SheetSectionLabel(shown.name),
        if (note != null)
          Padding(
            key: const Key('combo-executor-note'),
            padding: const EdgeInsets.fromLTRB(inset, 0, inset, 12),
            child: Text(note, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: inset),
          child: _ModelGrid(
            key: ValueKey(shown.executorId),
            models: shown.models,
            selected: model,
            reasonOf: (m) => shown.disabledReason == null && m.variants.every((c) => !catalog.selectable(c)) ? catalog.disabledReason(m.variants.first) : null,
            enabled: (m) => m.variants.any(catalog.selectable),
            onPick: _pickModel,
          ),
        ),
        if (efforts.length >= 2) ...[
          const SizedBox(height: 16),
          const SheetSectionLabel('思考深度'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: inset),
            child: SegmentedPill<String>(
              key: const Key('combo-effort'),
              height: 40,
              segments: [for (final c in efforts) PillSegment(c.comboRef, effortTextOf(c))],
              selected: efforts.any((c) => c.comboRef == _current?.comboRef) ? _current!.comboRef : efforts.first.comboRef,
              onChanged: _pickEffort,
            ),
          ),
        ],
      ]);
    }
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          const SheetTitleBar('交给谁'),
          body,
        ]),
      ),
    );
  }
}

/// 执行器条：放得下就是一条整宽的 [SegmentedPill]；放不下换成横向可滑的一排胶囊（dsh-go `_ChannelBar`）。
/// 不可选的执行器照样能点开看，名字后带「·」提示，原因写在条下面。
class _ExecutorBar extends StatelessWidget {
  const _ExecutorBar({required this.executors, required this.shown, required this.onChanged});

  final List<ComboExecutor> executors;
  final String shown;
  final ValueChanged<String> onChanged;

  static const height = 40.0;

  String _label(ComboExecutor e) => e.disabledReason == null ? e.name : '${e.name} ·';

  @override
  Widget build(BuildContext context) {
    const inset = SheetTitleBar.inset;
    return LayoutBuilder(builder: (context, constraints) {
      final room = constraints.maxWidth - 2 * inset;
      final labels = [for (final e in executors) _label(e)];
      if (SegmentedPill.naturalWidth(context, labels) <= room) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: inset),
          child: SegmentedPill<String>(
            key: const Key('combo-executors'),
            height: height,
            segments: [for (final e in executors) PillSegment(e.executorId, _label(e))],
            selected: shown,
            onChanged: onChanged,
          ),
        );
      }
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final dark = theme.brightness == Brightness.dark;
      return SizedBox(
        key: const Key('combo-executors'),
        height: MediaQuery.textScalerOf(context).scale(height),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: inset),
          itemCount: executors.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, i) {
            final e = executors[i];
            final selected = e.executorId == shown;
            return Semantics(
              button: true,
              selected: selected,
              inMutuallyExclusiveGroup: true,
              child: Pressable(
                onTap: () => onChanged(e.executorId),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    shape: const StadiumBorder(),
                    color: selected
                        ? (dark ? Colors.white.withValues(alpha: 0.2) : Colors.white)
                        : (dark ? Colors.white.withValues(alpha: 0.07) : colors.onSurface.withValues(alpha: 0.06)),
                  ),
                  child: Text(_label(e), style: SegmentedPill.labelStyle(context).copyWith(fontWeight: selected ? FontWeight.w600 : null)),
                ),
              ),
            );
          },
        ),
      );
    });
  }
}

/// 模型卡的副行：provider（dsh 成员）与「默认」（执行器报告的默认模型），没有就不写（BUG-20261206003）。
String? _noteOf(ComboModel m) {
  final parts = [?m.providerLabel, if (m.cliDefault) '默认'];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 模型卡两列一排（名字两行放不下时一列，dsh-go `_ModelGrid`）。
class _ModelGrid extends StatelessWidget {
  const _ModelGrid({super.key, required this.models, required this.selected, required this.reasonOf, required this.enabled, required this.onPick});

  final List<ComboModel> models;
  final ComboModel? selected;
  final String? Function(ComboModel) reasonOf;
  final bool Function(ComboModel) enabled;
  final ValueChanged<ComboModel> onPick;

  static const gap = 12.0;

  @override
  Widget build(BuildContext context) {
    Widget card(ComboModel m) => _ModelCard(
          key: ValueKey('combo-model-${m.executorId}-${m.model}'),
          name: m.label,
          note: reasonOf(m) ?? _noteOf(m),
          selected: identical(m, selected),
          onTap: enabled(m) ? () => onPick(m) : null,
        );
    return LayoutBuilder(builder: (context, constraints) {
      final twoColumns = _namesFit(context, (constraints.maxWidth - gap) / 2);
      if (!twoColumns) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < models.length; i++) ...[if (i > 0) const SizedBox(height: gap), card(models[i])],
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < models.length; i += 2) ...[
          if (i > 0) const SizedBox(height: gap),
          if (i + 1 < models.length)
            IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(child: card(models[i])),
                const SizedBox(width: gap),
                Expanded(child: card(models[i + 1])),
              ]),
            )
          else
            card(models[i]),
        ],
      ]);
    });
  }

  bool _namesFit(BuildContext context, double cardWidth) {
    final room = cardWidth - 2 * (_ModelCard.padding + _ModelCard.border) - 8 - _CheckMark.size;
    final painter = TextPainter(maxLines: 2, textDirection: Directionality.of(context), textScaler: MediaQuery.textScalerOf(context));
    try {
      final style = _ModelCard.nameStyle(Theme.of(context));
      for (final m in models) {
        painter.text = TextSpan(text: m.label, style: style);
        painter.layout(maxWidth: room);
        if (painter.didExceedMaxLines) return false;
      }
      return true;
    } finally {
      painter.dispose();
    }
  }
}

/// 一张模型卡：名字（最多两行）+ 一行副文，右上角选择圈；选中时卡面染淡主色、描主色细边（dsh-go `_ModelCard`）。
class _ModelCard extends StatelessWidget {
  const _ModelCard({super.key, required this.name, required this.note, required this.selected, required this.onTap});

  final String name;
  final String? note;
  final bool selected;
  final VoidCallback? onTap;

  static const radius = BorderRadius.all(Radius.circular(AppShape.lg));
  static const padding = 16.0;
  static const border = 1.5;

  static TextStyle? nameStyle(ThemeData theme) => theme.textTheme.titleSmall?.copyWith(height: 1.35);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return Semantics(
      button: true,
      enabled: onTap != null,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: note == null ? name : '$name，$note',
      onTap: onTap,
      excludeSemantics: true,
      child: Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: Pressable(
          onTap: onTap,
          child: GlassSurface(
            tier: GlassTier.card,
            borderRadius: radius,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.quick),
              curve: AppMotion.std,
              padding: const EdgeInsets.all(padding),
              decoration: ShapeDecoration(
                color: colors.primary.withValues(alpha: selected ? (dark ? 0.14 : 0.07) : 0),
                shape: RoundedSuperellipseBorder(
                  borderRadius: radius,
                  side: BorderSide(color: colors.primary.withValues(alpha: selected ? (dark ? 0.7 : 0.55) : 0), width: border),
                ),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Row(children: [
                  Expanded(child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: nameStyle(theme))),
                  const SizedBox(width: 8),
                  _CheckMark(selected: selected),
                ]),
                if (note != null) ...[
                  const SizedBox(height: 2),
                  Text(note!, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// 20 的选择圈：没选中是一道细环，选中是实心主色 + 白对勾（dsh-go `_CheckMark`）。
class _CheckMark extends StatelessWidget {
  const _CheckMark({required this.selected});

  final bool selected;

  static const size = 20.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ring = theme.brightness == Brightness.dark ? Colors.white.withValues(alpha: 0.22) : colors.onSurface.withValues(alpha: 0.18);
    final quick = AppMotion.of(context, AppMotion.quick);
    return SizedBox.square(
      dimension: size,
      child: Stack(fit: StackFit.expand, children: [
        DecoratedBox(decoration: ShapeDecoration(shape: CircleBorder(side: BorderSide(color: ring, width: 1.5)))),
        AnimatedScale(
          scale: selected ? 1 : 0.5,
          duration: quick,
          curve: AppMotion.std,
          child: AnimatedOpacity(
            opacity: selected ? 1 : 0,
            duration: quick,
            child: DecoratedBox(
              decoration: ShapeDecoration(color: colors.primary, shape: const CircleBorder()),
              child: Icon(AppIcons.selected, size: 14, color: colors.onPrimary),
            ),
          ),
        ),
      ]),
    );
  }
}
