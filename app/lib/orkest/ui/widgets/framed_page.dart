// dsh-go 的二级页外框（F044 T063）：左上玻璃返回键、标题在顶栏正中，不用 Material 的 AppBar。
// 内容自己滚动的页面（列表、文件树、diff）用它；内容是一列卡片的页面直接用 dsh-go 的 `AppPage.list`（带大标题）。
import 'package:flutter/material.dart';

import '../../../ui/common/capsule_chip.dart';
import '../../../ui/shell/page_frame.dart';

class FramedPage extends StatelessWidget {
  const FramedPage({super.key, required this.title, required this.body, this.actions = const []});
  final String title;
  final Widget body;

  /// 顶栏右侧的玻璃按钮（`GlassIconButton`）。
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => AppPage(
        title: title,
        leading: noBackLeading(context),
        showLargeTitle: false,
        padBottom: false,
        actions: actions,
        slivers: [SliverFillRemaining(hasScrollBody: true, child: body)],
      );
}

/// 没有上一页可回时（双栏的详情栏、导航器的第一页）不放返回键：与 Material AppBar 的 `automaticallyImplyLeading` 同一判据。
/// 给 `AppPage(leading: ...)` 用；null = 用 AppPage 自己的玻璃返回键。
Widget? noBackLeading(BuildContext context) =>
    (ModalRoute.of(context)?.impliesAppBarDismissal ?? false) ? null : const SizedBox.shrink();

/// 一排胶囊选择（dsh-go 抽屉筛选的样子），代替 Material 的 SegmentedButton / ChoiceChip 行；放不下时换行。
class CapsuleRow<T> extends StatelessWidget {
  const CapsuleRow({super.key, required this.items, required this.selected, required this.label, required this.onSelected, this.keyOf});
  final List<T> items;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  final Key? Function(T)? keyOf;

  @override
  // 放在不拉伸的列里（设置卡片）也靠左，与上下的字对齐。
  Widget build(BuildContext context) => Align(alignment: AlignmentDirectional.centerStart, child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final it in items)
          KeyedSubtree(
            key: keyOf?.call(it),
            child: _chip(it),
          ),
      ]));

  Widget _chip(T it) => CapsuleChoiceChip(label: label(it), selected: it == selected, onSelected: () => onSelected(it));
}
