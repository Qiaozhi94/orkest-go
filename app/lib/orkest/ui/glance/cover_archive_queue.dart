import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cover_actions.dart';
import 'glance_deck.dart';

const coverUndoWindow = Duration(seconds: 4);

final coverArchiveQueueProvider = Provider.family<CoverArchiveQueue, String>((ref, hostId) {
  final queue = CoverArchiveQueue();
  ref.onDispose(queue.dispose);
  return queue;
});

/// 每项归档的计时独立，折叠状态改变时由同一个 Host 队列继续处理。
class CoverArchiveQueue extends ChangeNotifier {
  final _pending = <String, ({GlanceCard card, Timer timer})>{};
  final hidden = <String>{};
  List<GlanceCard> get pending => [for (final entry in _pending.values) entry.card];
  String? notice;
  Timer? _noticeTimer;
  bool _disposed = false;

  void schedule(GlanceCard card, Future<CoverActionResult> Function(GlanceCard) commit) {
    if (!hidden.add(card.id)) return;
    _pending[card.id] = (
      card: card,
      timer: Timer(coverUndoWindow, () async {
        _pending.remove(card.id);
        notifyListeners();
        final result = await commit(card);
        if (_disposed) return;
        hidden.remove(card.id);
        notice = result.text;
        _noticeTimer?.cancel();
        _noticeTimer = Timer(const Duration(milliseconds: 2500), () {
          notice = null;
          notifyListeners();
        });
        notifyListeners();
      }),
    );
    notifyListeners();
  }

  void undo(String id) {
    final pending = _pending.remove(id);
    if (pending == null) return;
    pending.timer.cancel();
    hidden.remove(id);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _noticeTimer?.cancel();
    for (final entry in _pending.values) {
      entry.timer.cancel();
    }
    super.dispose();
  }
}

class CoverArchiveNotices extends StatelessWidget {
  const CoverArchiveNotices({super.key, required this.queue});
  final CoverArchiveQueue queue;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: queue,
    builder: (context, _) {
      final pending = queue.pending;
      final notice = queue.notice;
      if (pending.isEmpty && notice == null) return const SizedBox.shrink();
      final colors = Theme.of(context).colorScheme;
      return Material(
        key: const Key('glance-undo'),
        color: colors.inverseSurface,
        borderRadius: BorderRadius.circular(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 120),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final card in pending)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '待归档 · ${card.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: colors.onInverseSurface),
                        ),
                      ),
                      TextButton(
                        key: ValueKey('glance-undo:${card.id}'),
                        onPressed: () => queue.undo(card.id),
                        child: const Text('撤销'),
                      ),
                    ],
                  ),
                if (notice != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(notice, style: TextStyle(color: colors.onInverseSurface)),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
