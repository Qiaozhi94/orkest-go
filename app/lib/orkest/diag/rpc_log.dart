// 诊断记录（F044 T019，spec FR-010，AG-13）：最近 20 次 RPC（方法名与耗时）、最近 20 条错误（方法名、错误码、时间），
// 契约解码状态（失败时的方法名与字段路径）。**只记方法、码与时间，不记参数与正文**；只在本机内存，导出前再脱敏。
import 'dart:async';

import '../api/contract.dart';
import '../api/remote_channel.dart';

class RpcRecord {
  RpcRecord(this.method, this.at, {this.elapsed, this.stream = false});
  final String method;
  final DateTime at;
  final Duration? elapsed;
  final bool stream;
}

class ErrorRecord {
  ErrorRecord(this.method, this.code, this.at);
  final String method;
  final String code;
  final DateTime at;
}

class RpcLog {
  RpcLog({DateTime Function()? clock, this.capacity = 20}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  final int capacity;
  final List<RpcRecord> rpcs = [];
  final List<ErrorRecord> errors = [];

  /// 最近一次解码失败（read_only 的原因），null = 解码正常。
  ContractMismatch? lastMismatch;

  void _push<T>(List<T> l, T v) {
    l.add(v);
    if (l.length > capacity) l.removeAt(0);
  }

  void call(String method, Duration elapsed) => _push(rpcs, RpcRecord(method, _clock(), elapsed: elapsed));
  void stream(String method) => _push(rpcs, RpcRecord(method, _clock(), stream: true));

  void error(String method, Object e) {
    final f = classifyFailure(e);
    final code = switch (f) {
      GatewayError(:final code) => code,
      CoreUnready(:final code) => code,
      ContractFailure(:final mismatch) => mismatch == null ? 'contract' : 'decode',
      _ => f.runtimeType.toString(),
    };
    if (f is ContractFailure && f.mismatch != null) lastMismatch = f.mismatch;
    _push(errors, ErrorRecord(method, code, _clock()));
  }

  /// 结构化拒绝也记一条（码，不记 message）。
  void rejection(String method, String code) => _push(errors, ErrorRecord(method, code, _clock()));
}

/// 给 Remote 通道包一层记录（host_registry 构造通道时套上）。
class RecordingChannel implements RemoteChannel {
  RecordingChannel(this.inner, this.log);
  final RemoteChannel inner;
  final RpcLog log;

  @override
  Future<Object?> call(String endpoint, Map<String, Object?> args) async {
    final sw = Stopwatch()..start();
    try {
      final v = await inner.call(endpoint, args);
      log.call(endpoint, sw.elapsed);
      if (v is Map && v['ok'] == false && v['code'] is String) log.rejection(endpoint, v['code'] as String);
      return v;
    } on Object catch (e) {
      log.error(endpoint, e);
      rethrow;
    }
  }

  @override
  Stream<Object?> open(String endpoint, Map<String, Object?> args) {
    log.stream(endpoint);
    return inner.open(endpoint, args).handleError((Object e) {
      log.error(endpoint, e);
      throw e;
    });
  }
}
