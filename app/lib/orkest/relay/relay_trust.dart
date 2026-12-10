// Orkest 中继的信任与连接（Orkest F044 T053；design §2「连接」手机信任；spec「中继身份变了」）。
//
// App 只经 xa 上的自建中继（ds-harness-remote `apps/server`，nginx 以公网 IP + 自签证书终结 TLS）连 Host。
// 这里给 dsh_remote 的 `RemoteAccount` 一个钉住的 [HttpClient]（同时用于 HTTP API 与控制 WebSocket）：
// - 只连 [OrkestRelayConfig.serverUrl] 那一个 host:port，且必须是 https / wss；别的地址、明文 http 在连接之前拒绝；
// - TLS 只信内置的中继证书（`SecurityContext(withTrustedRoots: false)`），握手后再核对证书 DER 的 sha256；
// - 不走任何代理（`findProxy` 恒 DIRECT——dart:io 缺省会读环境里的代理变量；若仍被设了代理，连接工厂直接拒绝）；
// - 按 IP 连接，dart:io 不发 SNI（spec 不变量 8：SNI 里不出现域名）。
// 没配置（T055 部署中继之前）时一律拒绝，绝不退回系统根证书。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import 'relay_config.dart';

/// Why the pinned client refused a connection.
enum OrkestRelayRefusal {
  /// No relay configured in this build (before F044 T055).
  unconfigured,

  /// The request went somewhere other than the configured relay, or over plain http.
  wrongOrigin,

  /// The relay presented a certificate other than the pinned one（「中继身份变了」）.
  identityChanged,
}

/// A connection the pinned client refused; never retried as anything weaker.
class OrkestRelayTrustException implements IOException {
  const OrkestRelayTrustException(this.refusal, this.message);

  final OrkestRelayRefusal refusal;
  final String message;

  @override
  String toString() => 'OrkestRelayTrustException(${refusal.name}): $message';
}

/// The relay this build trusts: its origin and its certificate.
class OrkestRelayConfig {
  const OrkestRelayConfig({required this.serverUrl, required this.certificatePem});

  /// `https://<ip>:<port>`.
  final String serverUrl;

  /// The relay's self-signed certificate (PEM), the only one trusted.
  final String certificatePem;

  /// The build's relay, or null before one is configured.
  static OrkestRelayConfig? get bundled {
    if (orkestRelayServer.isEmpty || orkestRelayCertificatePem.isEmpty) return null;
    return const OrkestRelayConfig(serverUrl: orkestRelayServer, certificatePem: orkestRelayCertificatePem);
  }

  Uri get origin => Uri.parse(serverUrl);

  /// sha256 of the certificate's DER bytes (lower-case hex).
  String get fingerprint => sha256Hex(derOf(certificatePem));
}

/// DER bytes of the first certificate in [pem].
List<int> derOf(String pem) {
  final match = RegExp(r'-----BEGIN CERTIFICATE-----([\s\S]+?)-----END CERTIFICATE-----').firstMatch(pem);
  if (match == null) throw const FormatException('no certificate in PEM');
  return base64.decode(match.group(1)!.replaceAll(RegExp(r'\s'), ''));
}

String sha256Hex(List<int> bytes) => crypto.sha256.convert(bytes).toString();

int _portOf(Uri url) => url.hasPort ? url.port : (url.scheme == 'http' || url.scheme == 'ws' ? 80 : 443);

/// The pinned [HttpClient] for `RemoteAccount(httpClient:)`; also the
/// `customClient` of [orkestRelaySocketConnector]. [config] null = refuse everything.
HttpClient orkestRelayHttpClient(OrkestRelayConfig? config) {
  final context = SecurityContext(withTrustedRoots: false);
  if (config != null) context.setTrustedCertificatesBytes(utf8.encode(config.certificatePem));
  final client = HttpClient(context: context)
    ..findProxy = ((_) => 'DIRECT')
    ..badCertificateCallback = ((_, _, _) => false);
  client.connectionFactory = (url, proxyHost, _) {
    if (config == null) {
      throw const OrkestRelayTrustException(OrkestRelayRefusal.unconfigured, 'no Orkest relay configured');
    }
    // 设了代理时 dart:io 会把这里返回的 socket 当代理、先发 CONNECT：宁可拒绝，也不经代理连中继。
    if (proxyHost != null) {
      throw const OrkestRelayTrustException(OrkestRelayRefusal.wrongOrigin, 'the relay is reached directly, never through a proxy');
    }
    final origin = config.origin;
    final secure = url.scheme == 'https' || url.scheme == 'wss';
    if (!secure || url.host != origin.host || _portOf(url) != _portOf(origin)) {
      throw OrkestRelayTrustException(
        OrkestRelayRefusal.wrongOrigin,
        'only ${origin.scheme}://${origin.host}:${_portOf(origin)} is trusted, not ${url.scheme}://${url.host}:${_portOf(url)}',
      );
    }
    return SecureSocket.startConnect(
      origin.host,
      _portOf(origin),
      context: context,
      onBadCertificate: (_) => false,
    ).then((task) {
      final checked = task.socket
          .then<Socket>((socket) {
            final presented = socket.peerCertificate;
            if (presented == null || sha256Hex(presented.der) != config.fingerprint) {
              socket.destroy();
              throw const OrkestRelayTrustException(
                OrkestRelayRefusal.identityChanged,
                'the relay certificate is not the pinned one',
              );
            }
            return socket;
          })
          .catchError((Object error) {
            if (error is HandshakeException) {
              throw OrkestRelayTrustException(OrkestRelayRefusal.identityChanged, '$error');
            }
            throw error;
          });
      return ConnectionTask.fromSocket(checked, task.cancel);
    });
  };
  return client;
}

/// Control-WebSocket connector for `RemoteAccount(socketConnector:)`, over
/// [client] (the same pinned client). Same late-socket handling as dsh_remote's
/// default connector: a socket that arrives after the timeout is closed.
Future<WebSocket> Function(Uri url, Duration timeout) orkestRelaySocketConnector(HttpClient client) =>
    (url, timeout) {
      var expired = false;
      final opening = WebSocket.connect(url.toString(), customClient: client).then((socket) {
        if (expired) unawaited(socket.close(WebSocketStatus.normalClosure).catchError((Object _) {}));
        return socket;
      });
      return opening.timeout(
        timeout,
        onTimeout: () {
          expired = true;
          throw TimeoutException('Future not completed', timeout);
        },
      );
    };
