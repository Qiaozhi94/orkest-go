// 深链与桌面快捷方式（F044 T022，FR-009 / AG-14；design §0 D3）。
//
// 链接都只经本 App 自己的显式 Intent 进来（通知的 PendingIntent、清单里的静态快捷方式），清单不对外声明 scheme：
// - `orkestgo://inbox?host=<hostId>&item=<卡 id>`：点通知直达那一条（审批 → 审批详情，提问 → 作答，推荐 → 收件箱）；
// - `orkestgo://start`：长按桌面图标「新建任务」。
// - `orkestgo://activity?host=…&kind=room|session&id=…`：实时通知打开当前主机上的 Room 或独立会话。
// 链接先进 [LinkHub] 排队，主壳（已解锁、当前 Host 的槽已打开）取走后再导航；App 锁着时等解锁后再处理。
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../background/watch_platform.dart';
import 'services.dart';

sealed class AppLink {
  const AppLink();

  static AppLink? parse(String raw) {
    final u = Uri.tryParse(raw);
    // Pending notifications created by the prior APK can still carry the old scheme.
    if (u == null || (u.scheme != 'orkestgo' && u.scheme != 'ateliergo')) return null;
    switch (u.host) {
      case 'inbox':
        final host = u.queryParameters['host'];
        final item = u.queryParameters['item'];
        if (host == null || host.isEmpty || item == null || item.isEmpty) return null;
        return InboxLink(host, item);
      case 'activity':
        final host = u.queryParameters['host'];
        final id = u.queryParameters['id'];
        final kind = switch (u.queryParameters['kind']) {
          'room' => ActivityTargetKind.room,
          'session' => ActivityTargetKind.session,
          _ => null,
        };
        if (host == null || host.isEmpty || id == null || id.isEmpty || kind == null) return null;
        return ActivityLink(host, kind, id);
      case 'start':
        return const StartTaskLink();
    }
    return null;
  }
}

final class InboxLink extends AppLink {
  const InboxLink(this.hostId, this.itemId);
  final String hostId;
  final String itemId;
  @override
  bool operator ==(Object other) => other is InboxLink && other.hostId == hostId && other.itemId == itemId;
  @override
  int get hashCode => Object.hash(hostId, itemId);
}

enum ActivityTargetKind { room, session }

final class ActivityLink extends AppLink {
  const ActivityLink(this.hostId, this.kind, this.id);

  final String hostId;
  final ActivityTargetKind kind;
  final String id;

  String get uri => Uri(
    scheme: 'orkestgo',
    host: 'activity',
    queryParameters: {'host': hostId, 'kind': kind.name, 'id': id},
  ).toString();
}

final class StartTaskLink extends AppLink {
  const StartTaskLink();
  @override
  bool operator ==(Object other) => other is StartTaskLink;
  @override
  int get hashCode => 1;
}

class LinkHub extends ChangeNotifier {
  LinkHub(this.platform) {
    _sub = platform.events.listen((e) {
      if (e is LinkOpened) offer(e.uri);
    });
    unawaited(platform.takeLaunchLink().then((l) {
      if (l != null) offer(l);
    }, onError: (Object _) {}));
  }

  final WatchPlatform platform;
  late final StreamSubscription<WatchEvent> _sub;
  AppLink? _pending;

  AppLink? get pending => _pending;

  /// 收下一条链接（认不出的丢掉）；只留最新的一条。
  void offer(String raw) {
    final l = AppLink.parse(raw);
    if (l == null) return;
    _pending = l;
    notifyListeners();
  }

  /// 主壳取走待处理的链接。
  AppLink? take() {
    final l = _pending;
    _pending = null;
    return l;
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}

final linkHubProvider = Provider<LinkHub>((ref) {
  final hub = LinkHub(ref.watch(servicesProvider).watch);
  ref.onDispose(hub.dispose);
  return hub;
});
