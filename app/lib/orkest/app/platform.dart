// Orkest 部分的平台接缝（F044 T057；自分叉前的 atelier-go `lib/main.dart` 迁入）：系统网络状态、系统「下载」目录。
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';

import 'services.dart';
import '../state/host_registry.dart';

/// 系统网络状态（connectivity_plus）。
class ConnectivityNetwork implements NetworkMonitor {
  ConnectivityNetwork._(this.current);
  @override
  NetworkContext current;
  final _changes = StreamController<NetworkContext>.broadcast();
  @override
  Stream<NetworkContext> get changes => _changes.stream;

  static NetworkContext _of(List<ConnectivityResult> r) => NetworkContext(
        online: r.any((x) => x != ConnectivityResult.none),
        onWifi: r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet),
      );

  static Future<ConnectivityNetwork> start() async {
    final c = Connectivity();
    final n = ConnectivityNetwork._(_of(await c.checkConnectivity()));
    c.onConnectivityChanged.listen((r) {
      n.current = _of(r);
      n._changes.add(n.current);
    });
    return n;
  }
}

/// 系统「下载」目录（`orkest_go/downloads` 通道，Android 10+ 走 MediaStore；原生半边是 android 的 io/github/qiaozhi/ateliergo/DownloadsPlugin.kt，ATELIER PATCH 11 注册进引擎）。
class SystemDownloads implements DownloadSaver {
  const SystemDownloads();
  static const _channel = MethodChannel('orkest_go/downloads');
  @override
  Future<String> saveBytes(String name, Uint8List bytes, {String? mime}) async =>
      await _channel.invokeMethod<String>('save', {'name': name, 'bytes': bytes, 'mime': ?mime}) ?? '下载/$name';
}
