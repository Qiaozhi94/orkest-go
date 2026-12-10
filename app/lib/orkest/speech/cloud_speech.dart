// DeepSeek 云端语音识别（F044 T017，FR-011，design §4「外部服务」）：整段录音 → 文本，`POST /v1/tools/asr`，用本机设置里的
// DeepSeek API Key（只存 Keystore，只用于这里，NFR-004）。参照 dsh-go@53dc28a2 `app/lib/speech/deepseek_speech.dart` 的识别部分
// 新写：只保留「本机 Key 直连」一条路（没有经引擎桥代发的账号路线），不带语音合成（FR-012 已删除，不调用合成接口）。
//
// 录音只在内存里：这里把 PCM 包成 WAV（内存）整段上传，不写临时文件；上传后由调用方立即删除录音（voice_input.dart）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 云端识别（整段上传）。
abstract interface class CloudSpeech {
  Future<String> transcribe(Uint8List pcm16k, {required String apiKey});
}

/// DeepSeek 整段识别收的上限（≤ 120 s、≤ 8 MiB），留一点余量。
const deepSeekAsrMaxSeconds = 118;
const deepSeekAsrMaxBytes = 8 * 1024 * 1024;

enum CloudSpeechFailure { unauthorized, insufficientBalance, rateLimited, rejected, tooLarge, busy, network, protocol, insecure }

class CloudSpeechError implements Exception {
  const CloudSpeechError(this.failure, [this.detail = '']);
  final CloudSpeechFailure failure;

  /// 服务自己的话（截短）；从不含 Key。
  final String detail;

  /// 给人看的原因。
  String get message => switch (failure) {
        CloudSpeechFailure.unauthorized => 'DeepSeek 拒绝了这把 API Key，请到「设置 › 语音」检查',
        CloudSpeechFailure.insufficientBalance => 'DeepSeek 账户余额不足',
        CloudSpeechFailure.rateLimited => 'DeepSeek 请求太频繁，稍后再试',
        CloudSpeechFailure.rejected => 'DeepSeek 没能识别这段录音',
        CloudSpeechFailure.tooLarge => '录音太长：云端识别一次最长约 2 分钟',
        CloudSpeechFailure.busy => 'DeepSeek 暂时不可用，稍后再试',
        CloudSpeechFailure.network => '连不上 DeepSeek${detail.isEmpty ? '' : '（$detail）'}',
        CloudSpeechFailure.protocol => 'DeepSeek 的回复无法解析',
        CloudSpeechFailure.insecure => '云端识别只走 HTTPS',
      };

  @override
  String toString() => 'CloudSpeechError(${failure.name}${detail.isEmpty ? '' : ': $detail'})';
}

/// 测试缺省：不出网，恒失败。
class OfflineCloudSpeech implements CloudSpeech {
  const OfflineCloudSpeech();
  @override
  Future<String> transcribe(Uint8List pcm16k, {required String apiKey}) async =>
      throw const CloudSpeechError(CloudSpeechFailure.network, '测试环境不出网');
}

/// 直连 api.deepseek.com。[base] 只为测试指向回环地址；非回环一律要求 https（Key 不走明文）。
class DeepSeekCloudSpeech implements CloudSpeech {
  DeepSeekCloudSpeech({Uri? base, HttpClient Function()? client})
      : base = base ?? Uri.parse('https://api.deepseek.com'),
        _client = client ?? HttpClient.new;

  final Uri base;
  final HttpClient Function() _client;

  @override
  Future<String> transcribe(Uint8List pcm16k, {required String apiKey}) async {
    if (base.scheme != 'https' && !_loopback(base.host)) throw const CloudSpeechError(CloudSpeechFailure.insecure);
    if (pcm16k.length > deepSeekAsrMaxSeconds * 32000) throw const CloudSpeechError(CloudSpeechFailure.tooLarge);
    final wav = wavOf(pcm16k);
    final boundary = 'atelier-go-${Random.secure().nextInt(1 << 32).toRadixString(16)}${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    final head = utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="file"; filename="speech.wav"\r\nContent-Type: audio/wav\r\n\r\n');
    final tail = utf8.encode('\r\n--$boundary--\r\n');
    final client = _client()..connectionTimeout = const Duration(seconds: 15);
    try {
      final HttpClientResponse response;
      final List<int> body;
      try {
        final request = await client.postUrl(base.resolve('/v1/tools/asr')).timeout(const Duration(seconds: 20));
        request.headers
          ..set(HttpHeaders.authorizationHeader, 'Bearer $apiKey')
          ..set(HttpHeaders.contentTypeHeader, 'multipart/form-data; boundary=$boundary')
          ..contentLength = head.length + wav.length + tail.length;
        request
          ..add(head)
          ..add(wav)
          ..add(tail);
        response = await request.close().timeout(const Duration(seconds: 60));
        body = await response.fold<BytesBuilder>(BytesBuilder(copy: false), (b, chunk) {
          if (b.length + chunk.length > 256 * 1024) throw const CloudSpeechError(CloudSpeechFailure.protocol, 'reply too large');
          return b..add(chunk);
        }).timeout(const Duration(seconds: 60)).then((b) => b.takeBytes());
      } on CloudSpeechError {
        rethrow;
      } on TimeoutException {
        throw const CloudSpeechError(CloudSpeechFailure.busy, 'timeout');
      } on Object catch (e) {
        throw CloudSpeechError(CloudSpeechFailure.network, _scrub(e.toString().split('\n').first, apiKey));
      } finally {
        wav.fillRange(0, wav.length, 0);
      }
      if (response.statusCode != 200) throw CloudSpeechError(_failureOf(response.statusCode), _scrub(_detail(body), apiKey));
      return _textOf(body);
    } finally {
      client.close(force: true);
    }
  }
}

bool _loopback(String host) => host == 'localhost' || host == '127.0.0.1' || host == '::1' || host == '[::1]';

CloudSpeechFailure _failureOf(int status) => switch (status) {
      401 || 403 => CloudSpeechFailure.unauthorized,
      402 => CloudSpeechFailure.insufficientBalance,
      400 || 415 || 422 => CloudSpeechFailure.rejected,
      413 => CloudSpeechFailure.tooLarge,
      429 => CloudSpeechFailure.rateLimited,
      502 => CloudSpeechFailure.network,
      >= 500 => CloudSpeechFailure.busy,
      _ => CloudSpeechFailure.protocol,
    };

String _detail(List<int> body) {
  final text = utf8.decode(body.take(400).toList(), allowMalformed: true).trim();
  try {
    final json = jsonDecode(text);
    if (json is Map && json['error'] is Map && (json['error'] as Map)['message'] is String) return (json['error'] as Map)['message'] as String;
  } on FormatException {
    // 纯文本。
  }
  return text.replaceAll('\n', ' ');
}

String _scrub(String text, String apiKey) => apiKey.isEmpty ? text : text.replaceAll(apiKey, '***');

String _textOf(List<int> body) {
  Object? json;
  try {
    json = jsonDecode(utf8.decode(body));
  } on FormatException {
    throw const CloudSpeechError(CloudSpeechFailure.protocol, 'not JSON');
  }
  if (json is Map && json['text'] is String) return (json['text'] as String).trim();
  throw const CloudSpeechError(CloudSpeechFailure.protocol, 'no text');
}

/// 16 kHz 单声道 PCM16LE → WAV（44 字节头 + 数据），在内存里。
Uint8List wavOf(Uint8List pcm16k) {
  final out = Uint8List(44 + pcm16k.length);
  final h = ByteData.sublistView(out, 0, 44);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  h.setUint32(4, 36 + pcm16k.length, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little); // PCM
  h.setUint16(22, 1, Endian.little); // 单声道
  h.setUint32(24, 16000, Endian.little);
  h.setUint32(28, 32000, Endian.little); // 字节率
  h.setUint16(32, 2, Endian.little); // 块对齐
  h.setUint16(34, 16, Endian.little); // 位深
  ascii(36, 'data');
  h.setUint32(40, pcm16k.length, Endian.little);
  out.setRange(44, out.length, pcm16k);
  return out;
}
