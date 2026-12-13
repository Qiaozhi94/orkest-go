import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../notify/chat_alerts.dart' show alertTitle;
import '../../notify/live_activity.dart';
import '../../pets/pet_state.dart';
import '../api/orkest_api.dart' show RoomListRow;
import '../app/links.dart';
import '../state/connection_machine.dart';
import '../state/current_host.dart';
import '../state/room_list.dart';
import '../web_models/native_model.dart';

typedef OrkestLiveState = ({bool plainDsh, LiveActivity? activity});

final orkestLiveActivityProvider = NotifierProvider.autoDispose<OrkestLiveActivityController, OrkestLiveState>(
  OrkestLiveActivityController.new,
);

/// Projects the same live Room and gated native-session data as the Orkest lists.
class OrkestLiveActivityController extends Notifier<OrkestLiveState> {
  RoomListModel? _rooms;
  void Function()? _release;
  CurrentHost? _current;

  @override
  OrkestLiveState build() {
    final CurrentHost current;
    try {
      current = ref.watch(currentHostProvider);
    } on Object {
      // The work shell can mount after the notification bridge.
      return (plainDsh: false, activity: null);
    }
    _current = current;
    current.addListener(_onCurrent);
    ref.onDispose(() {
      current.removeListener(_onCurrent);
      _current = null;
      _bind(null);
    });
    _bind(current.state is Live ? current.lists?.rooms : null);
    return _snapshot();
  }

  void _bind(RoomListModel? rooms) {
    if (identical(_rooms, rooms)) return;
    _rooms?.removeListener(_onRows);
    _release?.call();
    _rooms = rooms;
    _release = rooms?.native.show();
    rooms?.addListener(_onRows);
  }

  void _onCurrent() {
    final current = _current;
    _bind(current?.state is Live ? current?.lists?.rooms : null);
    state = _snapshot();
  }

  void _onRows() => state = _snapshot();

  OrkestLiveState _snapshot() {
    final current = _current;
    final rooms = _rooms;
    if (current?.state is! Live || rooms == null) {
      return (plainDsh: current?.state is NoOrkest, activity: null);
    }
    return (
      plainDsh: false,
      activity: orkestActivityOf(
        rooms.slot.profile.hostId,
        rooms.liveRows.map(RoomListRow.new),
        rooms.native.liveDirectoryReady ? rooms.nativeRows : const [],
      ),
    );
  }
}

typedef _ActivityEntry = ({ActivityTargetKind kind, String id, String title, int updatedAt});

LiveActivity? orkestActivityOf(String hostId, Iterable<RoomListRow> rooms, Iterable<NativeRow> sessions) {
  final entries = <_ActivityEntry>[
    for (final room in rooms)
      if (room.hasRunningExecution == true && room.state == 'active' && room.archivedAt == null)
        (
          kind: ActivityTargetKind.room,
          id: room.roomId,
          title: room.title,
          updatedAt: DateTime.tryParse(room.lastActivityAt)?.millisecondsSinceEpoch ?? 0,
        ),
    for (final session in sessions)
      if (session.running && !session.archived)
        (kind: ActivityTargetKind.session, id: session.id, title: session.title, updatedAt: session.updatedAt.toInt()),
  ];
  if (entries.isEmpty) return null;
  final entry = entries.reduce((a, b) => b.updatedAt > a.updatedAt ? b : a);
  final l10n = appL10n;
  final status = l10n.liveWorking;
  return LiveActivity(
    kind: LiveKind.running,
    title: alertTitle(entry.title),
    text: entries.length == 1 ? status : '$status · ${l10n.liveRunsCount(entries.length)}',
    chip: l10n.liveChipWorking,
    publicText: status,
    mood: PetStateName.working,
    appLink: ActivityLink(hostId, entry.kind, entry.id).uri,
  );
}
