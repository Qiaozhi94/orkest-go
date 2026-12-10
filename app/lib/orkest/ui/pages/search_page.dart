// 本机搜索（F044 T033，spec FR-004「搜索」）：任务面与会话面的「搜索」共用。只在本机对已推送的任务、会话与通过判定的
// dsh 会话列表匹配（`searchAll`，web `command-search-model.ts` 的移植），最多 50 条、不含已归档；不发任何请求。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../state/session_search.dart' show matchRanges, searchTerms;
import '../../../ui/common/side_insets.dart';
import '../../../ui/shell/page_frame.dart';
import '../../../ui/shell/session_search_page.dart' show HighlightedText, SessionSearchField;
import '../../../ui/theme/theme.dart';

import '../../../ui/theme/app_icons.dart';
import '../../state/search.dart';
import '../../state/surface_lists.dart';
import '../../web_models/native_model.dart';
import '../adaptive/nav_scope.dart';
import '../navigation.dart';
import 'room_entry.dart';

Future<void> openSearch(BuildContext context, SurfaceLists lists) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SearchPage(lists: lists)));

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.lists});
  final SurfaceLists lists;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _q = TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    _q.dispose();
    _focus.dispose();
    super.dispose();
  }

  List<SearchResult> _results() {
    final rooms = widget.lists.rooms;
    final n = rooms.native;
    return searchAll(
      tasks: widget.lists.tasks.rows,
      rooms: rooms.rows,
      native: nativeSearchRowsOf(n.list, n.workspaces, n.member, profileDir: n.profileDir),
      query: _q.text,
    );
  }

  void _open(SearchResult r) {
    if (r.kind == SearchKind.task && r.roomId == null) return;
    // 在主壳之下：先收起搜索页，再在所在面的详情里打开（单栏推成详情页、双栏显示在详情栏）。
    if (NavScope.navOf(context) != null) Navigator.of(context).pop();
    switch (r.kind) {
      case SearchKind.task:
        openRoom(context, r.roomId!, r.title, rowKey: 'task-row:${r.id}');
      case SearchKind.room:
        openRoom(context, r.id, r.title, surface: Surface.sessions, rowKey: 'session-row:${r.id}');
      case SearchKind.native:
        openDshSession(context, r.id, r.title, rowKey: 'session-row:${r.id}');
    }
  }

  // F044 T063：dsh-go 搜索页（SessionSearchPage）的样子——顶上玻璃返回键 + 玻璃搜索框，下面是结果行，命中的字高亮。
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final padding = MediaQuery.paddingOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dshSystemOverlay(theme.brightness),
      child: AppBackdrop(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: SideSafeArea(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(height: padding.top),
              BackdropGroup(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                  child: Row(children: [
                    GlassIconButton(icon: AppIcons.back, tooltip: '返回', onPressed: () => Navigator.of(context).maybePop()),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SessionSearchField(
                        key: const Key('search-input'),
                        controller: _q,
                        focusNode: _focus,
                        hint: '搜索任务与会话（不含已归档）',
                        onClear: () => setState(_q.clear),
                      ),
                    ),
                  ]),
                ),
              ),
              Expanded(
                child: ListenableBuilder(
                  listenable: Listenable.merge([widget.lists.tasks, widget.lists.rooms, _q]),
                  builder: (context, _) {
                    if (_q.text.trim().isEmpty) return const SizedBox.shrink();
                    final results = _results();
                    if (results.isEmpty) {
                      return Center(child: Text('没有命中', style: theme.textTheme.bodyMedium?.copyWith(color: DshColors.of(context).textTertiary)));
                    }
                    final terms = searchTerms(_q.text);
                    return ListView(
                      key: const Key('search-results'),
                      padding: EdgeInsets.fromLTRB(12, 4, 12, padding.bottom + 16),
                      children: [for (final r in results) _ResultRow(result: r, terms: terms, onTap: () => _open(r))],
                    );
                  },
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 一条结果：与 dsh-go 的 [SearchResultTile] 同样的圆角按压与排版；左边是种类图标，标题里命中的字高亮。
class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.result, required this.terms, required this.onTap});
  final SearchResult result;
  final List<String> terms;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tertiary = DshColors.of(context).textTertiary;
    final enabled = r.kind != SearchKind.task || r.roomId != null;
    final title = '${r.key == null ? '' : '${r.key} '}${r.title}';
    final hit = TextStyle(color: scheme.primary, fontWeight: FontWeight.w600);
    return Material(
      key: Key('search-result:${r.kind.name}:${r.id}'),
      type: MaterialType.transparency,
      child: InkWell(
        onTap: enabled ? onTap : null,
        customBorder: Squircle.border(AppShape.md),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 10),
              child: Icon(r.kind == SearchKind.task ? AppIcons.todo : AppIcons.chat, size: 18, color: tertiary),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                HighlightedText(
                  title,
                  ranges: matchRanges(title, terms),
                  maxLines: 1,
                  style: theme.textTheme.bodyLarge!.copyWith(
                    fontSize: 15,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                    color: enabled ? scheme.onSurface : scheme.onSurfaceVariant,
                  ),
                  highlight: hit,
                ),
                if (r.subtitle case final sub?) ...[
                  const SizedBox(height: 2),
                  HighlightedText(
                    sub,
                    ranges: matchRanges(sub, terms),
                    maxLines: 2,
                    style: theme.textTheme.bodySmall!.copyWith(fontSize: 13, height: 1.45, color: scheme.onSurfaceVariant),
                    highlight: hit,
                  ),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
