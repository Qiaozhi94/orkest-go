// @ 提及的会话来源闸（F044 T058，ATELIER_PATCHES 补丁 13）：`state/mention_state.dart` 的 `mentionSourceProvider` 套这一层。
// 只过滤，不调用任何会话接口（候选查询仍由 dsh-go 的 [MentionSource] 发出）。
import 'package:dsh_client/dsh_client.dart';

import '../../state/mention_state.dart' show MentionSource;
import '../app/dsh_session_visibility.dart';

/// @ 提及的候选来源套一层判定（`state/mention_state.dart` 的 ATELIER PATCH 13）：会话候选与 `session/list` 只留放行的，
/// 文件候选不变。判定在每次调用时现读。
final class OrkestFilteredMentionSource implements MentionSource {
  OrkestFilteredMentionSource(this.inner, this.visibility);
  final MentionSource inner;
  final DshSessionVisibility Function() visibility;

  @override
  Future<List<FileReferenceCandidate>> files(String sessionId, String query) => inner.files(sessionId, query);

  @override
  Future<List<SessionReferenceCandidate>> sessions(String sessionId, String query) async =>
      visibility().where(await inner.sessions(sessionId, query), (c) => c.sessionId);

  @override
  Future<List<SessionSummary>> allSessions() async => visibility().where(await inner.allSessions(), (s) => s.sessionId);
}
