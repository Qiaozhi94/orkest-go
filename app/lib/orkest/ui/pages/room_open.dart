// 打开一个 Room 页（任务行、会话行、派工成功后都经这里）。[notice] = 首派没发出等要在 Room 顶部写明的原因。
import 'package:flutter/material.dart';

import '../../state/current_host.dart';
import '../../state/room.dart';
import 'room_page.dart';

Future<void> openRoomPage(BuildContext context, CurrentHost current, String roomId, {String? title, String? notice}) async {
  final slot = current.slot;
  if (slot == null) return;
  final model = RoomModel(slot, current.policy, roomId);
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RoomPage(key: Key('room-page:$roomId'), model: model, notice: notice, title: title)));
  model.dispose();
}
