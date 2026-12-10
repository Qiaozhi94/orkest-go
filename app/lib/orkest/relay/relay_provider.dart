// Orkest 中继的钉住客户端（Orkest F044 T053）：relayBackendProvider（hosts_state.dart 的 ATELIER PATCH）从这里取。
//
// 正式运行时恒为钉住的客户端（没配置中继时它拒绝一切连接）。只有连本机假服务器的上游测试把它覆盖成 null，
// 回到上游「不注入、用 dart:io 缺省客户端」的行为（ATELIER_PATCHES.md「中继证书钉住」）。
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'relay_trust.dart';

final orkestRelayHttpClientProvider = Provider<HttpClient?>((ref) {
  final client = orkestRelayHttpClient(OrkestRelayConfig.bundled);
  ref.onDispose(() => client.close(force: true));
  return client;
});
