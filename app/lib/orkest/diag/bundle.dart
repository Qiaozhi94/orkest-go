// 脱敏诊断包（F044 T019，FR-010）：构造时就不放秘密（cookie、证书、私钥、令牌都不在诊断数据里），导出前再过一遍
// [redact]（令牌、cookie、PEM 块、私网与 tailnet 地址）兜底。只含方法名、码、时间与连接概况，不含参数与正文。
import 'dart:convert';

import '../state/connection_machine.dart';
import '../state/host_registry.dart';

final _patterns = <(RegExp, String)>[
  (RegExp(r'-----BEGIN [A-Z ]+-----[\s\S]*?-----END [A-Z ]+-----'), '<pem>'),
  (RegExp(r'token=[^&\s"]+'), 'token=<redacted>'),
  (RegExp(r'dsh-auth-[A-Za-z0-9_-]+=?[^\s";]*'), 'dsh-auth-<redacted>'),
  (RegExp(r'v1\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'), '<cookie>'),
  (RegExp(r'\b(10|192\.168|172\.(1[6-9]|2\d|3[01])|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}(\.\d{1,3})?\b'), '<lan-ip>'),
  (RegExp(r'\b[a-z0-9-]+\.ts\.net\b'), '<tailnet>'),
  (RegExp(r'sk-[A-Za-z0-9]{16,}'), '<api-key>'),
];

String redact(String s) {
  var out = s;
  for (final (re, rep) in _patterns) {
    out = out.replaceAll(re, rep);
  }
  return out;
}

/// 诊断包（JSON 文本，已脱敏）。
String diagnosticsBundle(HostSlot slot, {required String appVersion, required String buildCommit, DateTime? now}) {
  final d = slot.diagnostics;
  final s = slot.state.value;
  final facts = slot.coreFacts;
  final j = <String, Object?>{
    'generatedAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
    'app': {'version': appVersion, 'commit': buildCommit},
    'host': slot.profile.name,
    'state': s.runtimeType.toString(),
    if (s is ReadOnly) 'readOnly': {'reason': s.reason.name},
    if (s is CoreUnreadyState) 'core': s.code,
    'path': d.pathDescription,
    'reconnects': d.reconnects,
    'lastReconnectReason': d.lastReconnectReason,
    'atelierBuild': facts == null ? null : {'version': facts.build.version, 'commit': facts.build.commit},
    'decode': d.log.lastMismatch == null ? 'ok' : {'method': d.log.lastMismatch!.method, 'path': d.log.lastMismatch!.path, 'reason': d.log.lastMismatch!.reason},
    'rpcs': [for (final r in d.log.rpcs) {'method': r.method, 'at': r.at.toUtc().toIso8601String(), if (r.elapsed != null) 'ms': r.elapsed!.inMilliseconds, if (r.stream) 'stream': true}],
    'errors': [for (final e in d.log.errors) {'method': e.method, 'code': e.code, 'at': e.at.toUtc().toIso8601String()}],
  };
  return redact(const JsonEncoder.withIndent('  ').convert(j));
}
