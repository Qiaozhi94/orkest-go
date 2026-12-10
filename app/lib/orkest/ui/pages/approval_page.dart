// 审批详情（AG-04，FR-003）：同一张审批卡（五种动作）+ 工作目录、任务审批档（改档请在桌面）。
// 条目在打开期间被结算（从收件箱消失）：显示「已处理」，按钮置灰（spec §3 边界场景）。
import 'package:flutter/material.dart';

import '../../../ui/common/list_page_row.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/theme/app_icons.dart';

import '../../state/inbox.dart';
import 'inbox_cards.dart';
import '../widgets/framed_page.dart';
import '../widgets/conn_banner.dart';

class ApprovalPage extends StatefulWidget {
  const ApprovalPage({super.key, required this.model, required this.itemId});
  final InboxModel model;
  final String itemId;

  @override
  State<ApprovalPage> createState() => _ApprovalPageState();
}

class _ApprovalPageState extends State<ApprovalPage> {
  InboxItem? _last;

  @override
  Widget build(BuildContext context) {
    // F044 T063：dsh-go 的二级页（大标题、玻璃返回键）+ 卡片行，不再用 Material 的 AppBar / ListTile。
    return AppPage(
      title: '审批',
      leading: noBackLeading(context),
      slivers: [SliverList.list(children: [
        OrkestConnBanner(slot: widget.model.slot, padding: const EdgeInsets.fromLTRB(16, 0, 16, 12)),
        ListenableBuilder(
          listenable: Listenable.merge([widget.model, widget.model.slot.state]),
          builder: (context, _) {
            final live = widget.model.byId(widget.itemId);
            if (live != null) _last = live;
            final it = live ?? _last;
            // 收件箱还没读到（如 Activity 重建后恢复的选中项）时写「正在读取」，读到了仍找不到才是「已处理」。
            if (it == null) {
              return Padding(padding: const EdgeInsets.all(24), child: Center(child: Text(widget.model.loaded ? '这条已处理' : '正在读取…')));
            }
            final info = widget.model.cardInfo[it.id];
            if (info == null && live != null) widget.model.loadCardInfo(it);
            final settled = live == null;
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (settled)
                const Padding(padding: EdgeInsets.fromLTRB(24, 0, 24, 8), child: Text('已处理', key: Key('settled'), style: TextStyle(fontWeight: FontWeight.w600))),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ApprovalCard(
                  model: widget.model,
                  item: it,
                  full: true,
                  blocked: settled ? '已处理' : blockedOf(widget.model),
                  onRemember: settled ? null : () => showRememberSheet(context, widget.model, it),
                ),
              ),
              const SizedBox(height: 16),
              ListPageCard(children: [
                ListPageRow(icon: AppIcons.folder, title: '工作目录', subtitle: '${(info?.subject ?? it.approval?.subject)?['cwd'] ?? '—'}', subtitleMaxLines: 2),
                ListPageRow(icon: AppIcons.permissions, title: '任务审批档', subtitle: info == null ? '—' : '${tierText(info.tier)} · 改档请在桌面'),
              ]),
            ]);
          },
        ),
      ])],
    );
  }
}
