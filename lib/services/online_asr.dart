import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';

import 'settings.dart';

/// Result delivered by the online recognizer.
/// [isFinal] = true means a finalized sentence; false is interim.
class OnlineAsrResult {
  final String text;
  final bool isFinal;
  OnlineAsrResult(this.text, this.isFinal);
}

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

String _hex32() {
  const chars = '0123456789abcdef';
  final r = math.Random(DateTime.now().microsecondsSinceEpoch);
  final b = StringBuffer();
  for (var i = 0; i < 32; i++) {
    b.write(chars[r.nextInt(16)]);
  }
  return b.toString();
}

String _uuid() {
  final h = _hex32();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20, 32)}';
}

/// Float32 samples -> PCM16LE bytes (the wire format every provider wants).
Uint8List _pcm16(Float32List samples) {
  final pcm = Uint8List(samples.length * 2);
  final bd = ByteData.view(pcm.buffer);
  for (var i = 0; i < samples.length; i++) {
    var v = (samples[i] * 32767).round();
    if (v > 32767) v = 32767;
    if (v < -32768) v = -32768;
    bd.setInt16(i * 2, v, Endian.little);
  }
  return pcm;
}

/// Alibaba Cloud POP percent-encoding (RFC 3986 subset).
String _aliEncode(String s) => Uri.encodeComponent(s)
    .replaceAll('+', '%20')
    .replaceAll('*', '%2A')
    .replaceAll('%7E', '~');

String _b64HmacSha1(String key, String data) => base64.encode(
      Hmac(sha1, utf8.encode(key)).convert(utf8.encode(data)).bytes,
    );

/// Strip credentials from anything written to diagnostics. WebSocket/HTTP
/// exceptions can echo the full request URL (which carries access_token /
/// signa / signature), so redact those query values before logging.
String _redact(String s) {
  var r = s;
  for (final k in const [
    'access_token', 'token', 'signa', 'signature', 'secretid', 'secretkey', 'key'
  ]) {
    r = r.replaceAllMapped(
      RegExp('($k)=([^&\\s]+)', caseSensitive: false),
      (m) => '${m.group(1)}=***',
    );
  }
  return r.replaceAll(
    RegExp(r'Bearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false),
    'Bearer ***',
  );
}

/// Some Xfyun rtasr deployments return gzip+base64 instead of plain JSON.
String _decodeXfData(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return '';
  try {
    jsonDecode(t);
    return t;
  } catch (_) {}
  try {
    final bytes = base64.decode(t);
    return utf8.decode(gzip.decode(bytes));
  } catch (_) {
    return '';
  }
}

// ---------------------------------------------------------------------------
// Provider abstraction
// ---------------------------------------------------------------------------

abstract class AsrProvider {
  final void Function(OnlineAsrResult) onResult;
  final void Function(String) onFallback;
  final void Function(String)? onDiag;

  bool connected = false;

  AsrProvider({
    required this.onResult,
    required this.onFallback,
    this.onDiag,
  });

  void log(String msg) => onDiag?.call(_redact(msg));

  Future<bool> connect();
  void feed(Float32List samples);
  void finish();
  void dispose();
}

// ---------------------------------------------------------------------------
// Baidu realtime ASR (qianfan-asr-v1)
// ---------------------------------------------------------------------------

class BaiduAsr extends AsrProvider {
  static const String _defaultUrl =
      'wss://aip.baidubce.com/ws/2.0/speech/publiccloudspeech/v1/asr';

  final String apiKey;
  final String accessToken;
  final String model;

  IOWebSocketChannel? _channel;
  StreamSubscription? _sub;

  BaiduAsr({
    required this.apiKey,
    this.accessToken = '',
    this.model = 'qianfan-asr-v1',
    required super.onResult,
    required super.onFallback,
    super.onDiag,
  });

  @override
  Future<bool> connect() async {
    final sn = DateTime.now().microsecondsSinceEpoch.toString();
    final uri = Uri.parse(_defaultUrl).replace(queryParameters: {
      'sn': sn,
      if (apiKey.isEmpty && accessToken.isNotEmpty) 'access_token': accessToken,
    });
    final headers = <String, dynamic>{
      if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
    };
    try {
      _channel = IOWebSocketChannel.connect(
        uri,
        headers: headers,
        connectTimeout: const Duration(seconds: 8),
      );
      await _channel!.ready.timeout(const Duration(seconds: 8));
      _sub = _channel!.stream.listen(
        _onMessage,
        onError: (e) {
          log('消息错误: $e');
          connected = false;
          onFallback('在线ASR连接错误: $e');
        },
        onDone: () {
          log('服务端关闭连接');
          connected = false;
        },
        cancelOnError: false,
      );
      _channel!.sink.add(jsonEncode({
        'type': 'START',
        'data': {'model': model, 'format': 'pcm', 'sample': 16000},
      }));
      connected = true;
      log('百度已连接，START 已发送 model=$model');
      return true;
    } catch (e) {
      log('百度连接失败: $e');
      connected = false;
      onFallback('百度在线ASR连接失败: $e');
      return false;
    }
  }

  void _onMessage(dynamic message) {
    if (message is! String) return;
    try {
      final m = jsonDecode(message) as Map<String, dynamic>;
      final type = m['type'] as String? ?? '';
      final errNo = (m['err_no'] as num?)?.toInt() ?? 0;
      final result = m['result'] as String? ?? '';
      if (errNo != 0) {
        log('百度服务端错误 err_no=$errNo ${m['err_msg'] ?? ''}');
        onFallback('百度ASR错误($errNo): ${m['err_msg'] ?? ''}');
        return;
      }
      if (type == 'MID_TEXT' && result.isNotEmpty) {
        onResult(OnlineAsrResult(result, false));
      } else if (type == 'FIN_TEXT' && result.isNotEmpty) {
        onResult(OnlineAsrResult(result, true));
      }
    } catch (e) {
      log('百度结果解析失败: $e');
    }
  }

  @override
  void feed(Float32List samples) {
    if (!connected || _channel == null) return;
    _channel!.sink.add(_pcm16(samples));
  }

  @override
  void finish() {
    if (!connected || _channel == null) return;
    _channel!.sink.add(jsonEncode({'type': 'FINISH'}));
    log('百度 FINISH 已发送');
  }

  @override
  void dispose() {
    connected = false;
    _sub?.cancel();
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }
}

// ---------------------------------------------------------------------------
// Alibaba Cloud ISI (SpeechTranscriber) — token auto-acquired via AccessKey
// ---------------------------------------------------------------------------

class AliyunAsr extends AsrProvider {
  final String appKey; // ISI project Appkey
  final String accessKeyId;
  final String accessKeySecret;

  IOWebSocketChannel? _channel;
  StreamSubscription? _sub;
  String _taskId = '';

  // Token is reusable across connects for its lifetime (hours). Cache it so
  // frequent start/stop does not hit the CreateToken OpenAPI every time.
  static String? _cachedToken;
  static String? _cachedKeyId;
  static DateTime? _cachedExpire;

  AliyunAsr({
    required this.appKey,
    required this.accessKeyId,
    required this.accessKeySecret,
    required super.onResult,
    required super.onFallback,
    super.onDiag,
  });

  Future<String> _fetchToken() async {
    final now = DateTime.now();
    if (_cachedToken != null &&
        _cachedKeyId == accessKeyId &&
        _cachedExpire != null &&
        now.isBefore(_cachedExpire!.subtract(const Duration(minutes: 5)))) {
      log('阿里云: 复用缓存 Token');
      return _cachedToken!;
    }
    final params = <String, String>{
      'AccessKeyId': accessKeyId,
      'Action': 'CreateToken',
      'Version': '2019-02-28',
      'RegionId': 'cn-shanghai',
      'Format': 'JSON',
      'SignatureMethod': 'HMAC-SHA1',
      'SignatureVersion': '1.0',
      'SignatureNonce': _uuid(),
      'Timestamp': '${DateTime.now().toUtc().toIso8601String().substring(0, 19)}Z',
    };
    final keys = params.keys.toList()..sort();
    final canonical = keys.map((k) => '${_aliEncode(k)}=${_aliEncode(params[k]!)}').join('&');
    final stringToSign = 'GET&${_aliEncode('/')}&${_aliEncode(canonical)}';
    final signature = _b64HmacSha1('$accessKeySecret&', stringToSign);
    final url = 'https://nls-meta.cn-shanghai.aliyuncs.com/?$canonical'
        '&Signature=${_aliEncode(signature)}';
    final resp = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}: ${resp.body}');
    }
    final m = jsonDecode(resp.body) as Map<String, dynamic>;
    final tokenObj = m['Token'] as Map<String, dynamic>?;
    final token = tokenObj?['Id'] as String? ?? '';
    if (token.isEmpty) throw Exception('Token 为空: ${resp.body}');
    // ExpireTime is seconds since epoch when provided; fall back to 1 hour.
    final expSec = (tokenObj?['ExpireTime'] as num?)?.toInt();
    _cachedToken = token;
    _cachedKeyId = accessKeyId;
    _cachedExpire = expSec != null
        ? DateTime.fromMillisecondsSinceEpoch(expSec * 1000)
        : now.add(const Duration(hours: 1));
    return token;
  }

  Map<String, dynamic> _header(String name) => {
        'message_id': _hex32(),
        'task_id': _taskId,
        'namespace': 'SpeechTranscriber',
        'name': name,
        'appkey': appKey,
      };

  @override
  Future<bool> connect() async {
    try {
      log('阿里云: 获取 Token…');
      final token = await _fetchToken();
      log('阿里云: Token 获取成功');
      _taskId = _hex32();
      final uri = Uri.parse(
        'wss://nls-gateway-cn-shanghai.aliyuncs.com/ws/v1?token=$token',
      );
      final ready = Completer<bool>();
      _channel = IOWebSocketChannel.connect(uri, connectTimeout: const Duration(seconds: 8));
      await _channel!.ready.timeout(const Duration(seconds: 8));
      _sub = _channel!.stream.listen(
        (message) => _onMessage(message, ready),
        onError: (e) {
          log('阿里云消息错误: $e');
          connected = false;
          onFallback('阿里云ASR错误: $e');
        },
        onDone: () {
          log('阿里云服务端关闭连接');
          connected = false;
        },
        cancelOnError: false,
      );
      _channel!.sink.add(jsonEncode({
        'header': _header('StartTranscription'),
        'payload': {
          'format': 'pcm',
          'sample_rate': 16000,
          'enable_intermediate_result': true,
          'enable_punctuation_prediction': true,
          'enable_inverse_text_normalization': true,
        },
      }));
      final ok = await ready.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => false,
      );
      if (!ok) {
        log('阿里云: 未收到 TranscriptionStarted');
        onFallback('阿里云ASR启动超时');
        return false;
      }
      connected = true;
      log('阿里云: TranscriptionStarted，可发送音频');
      return true;
    } catch (e) {
      log('阿里云连接失败: $e');
      connected = false;
      onFallback('阿里云ASR连接失败: $e');
      return false;
    }
  }

  void _onMessage(dynamic message, Completer<bool> ready) {
    if (message is! String) return;
    try {
      final m = jsonDecode(message) as Map<String, dynamic>;
      final header = (m['header'] as Map<String, dynamic>?) ?? {};
      final name = header['name'] as String? ?? '';
      final status = (header['status'] as num?)?.toInt() ?? 0;
      final payload = (m['payload'] as Map<String, dynamic>?) ?? {};
      if (status != 0 && status != 20000000) {
        log('阿里云任务失败 status=$status ${header['status_text'] ?? ''}');
        onFallback('阿里云ASR失败($status): ${header['status_text'] ?? ''}');
        return;
      }
      switch (name) {
        case 'TranscriptionStarted':
          if (!ready.isCompleted) ready.complete(true);
          break;
        case 'TranscriptionResultChanged':
          final text = payload['result'] as String? ?? '';
          if (text.isNotEmpty) onResult(OnlineAsrResult(text, false));
          break;
        case 'SentenceEnd':
          final text = payload['result'] as String? ?? '';
          if (text.isNotEmpty) onResult(OnlineAsrResult(text, true));
          break;
        case 'TranscriptionCompleted':
          log('阿里云: TranscriptionCompleted');
          break;
      }
    } catch (e) {
      log('阿里云结果解析失败: $e');
    }
  }

  @override
  void feed(Float32List samples) {
    if (!connected || _channel == null) return;
    _channel!.sink.add(_pcm16(samples));
  }

  @override
  void finish() {
    if (!connected || _channel == null) return;
    _channel!.sink.add(jsonEncode({'header': _header('StopTranscription')}));
    log('阿里云 StopTranscription 已发送');
  }

  @override
  void dispose() {
    connected = false;
    _sub?.cancel();
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }
}

// ---------------------------------------------------------------------------
// Tencent Cloud ASR V2 (WebSocket + HMAC-SHA1 signature)
// ---------------------------------------------------------------------------

class TencentAsr extends AsrProvider {
  final String appId;
  final String secretId;
  final String secretKey;
  final String engineModel;

  IOWebSocketChannel? _channel;
  StreamSubscription? _sub;

  TencentAsr({
    required this.appId,
    required this.secretId,
    required this.secretKey,
    required this.engineModel,
    required super.onResult,
    required super.onFallback,
    super.onDiag,
  });

  @override
  Future<bool> connect() async {
    try {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final voiceId = _uuid();
      final params = <String, String>{
        'secretid': secretId,
        'timestamp': '$now',
        'expired': '${now + 86400}',
        'nonce': '${math.Random().nextInt(1000000000)}',
        'engine_model_type': engineModel,
        'voice_id': voiceId,
        'voice_format': '1', // pcm
        'needvad': '1',
        'filter_dirty': '0',
        'filter_modal': '0',
        'filter_punc': '0',
        'convert_num_mode': '1',
        'domain': '2', // 电影领域
      };
      final sorted = params.keys.toList()..sort();
      final raw = 'asr.cloud.tencent.com/asr/v2/$appId?'
          '${sorted.map((k) => '$k=${params[k]}').join('&')}';
      final signature = _b64HmacSha1(secretKey, raw);
      final query = '${sorted
              .map((k) => '${Uri.encodeComponent(k)}=${Uri.encodeComponent(params[k]!)}')
              .join('&')}'
          '&signature=${Uri.encodeComponent(signature)}';
      final url = 'wss://asr.cloud.tencent.com/asr/v2/$appId?$query';
      final ready = Completer<bool>();
      _channel = IOWebSocketChannel.connect(Uri.parse(url), connectTimeout: const Duration(seconds: 8));
      await _channel!.ready.timeout(const Duration(seconds: 8));
      _sub = _channel!.stream.listen(
        (message) => _onMessage(message, ready),
        onError: (e) {
          log('腾讯云消息错误: $e');
          connected = false;
          onFallback('腾讯云ASR错误: $e');
        },
        onDone: () {
          log('腾讯云服务端关闭连接');
          connected = false;
        },
        cancelOnError: false,
      );
      final ok = await ready.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => false,
      );
      if (!ok) {
        log('腾讯云: 未收到握手成功');
        onFallback('腾讯云ASR握手超时');
        return false;
      }
      connected = true;
      log('腾讯云: 握手成功 model=$engineModel');
      return true;
    } catch (e) {
      log('腾讯云连接失败: $e');
      connected = false;
      onFallback('腾讯云ASR连接失败: $e');
      return false;
    }
  }

  void _onMessage(dynamic message, Completer<bool> ready) {
    if (message is! String) return;
    try {
      final m = jsonDecode(message) as Map<String, dynamic>;
      final code = (m['code'] as num?)?.toInt() ?? 0;
      if (code != 0) {
        log('腾讯云错误 code=$code ${m['message'] ?? ''}');
        onFallback('腾讯云ASR错误($code): ${m['message'] ?? ''}');
        return;
      }
      if (!ready.isCompleted) {
        ready.complete(true);
        log('腾讯云: 握手确认 code=0');
        // Handshake message has no sentences; nothing else to do.
        return;
      }
      final sentences = m['sentences'];
      if (sentences is List) {
        for (final item in sentences) {
          if (item is! Map) continue;
          final text = item['sentence'] as String? ?? '';
          final type = (item['sentence_type'] as num?)?.toInt() ?? 0;
          if (text.isNotEmpty) onResult(OnlineAsrResult(text, type == 1));
        }
      } else if (sentences is Map) {
        final text = sentences['sentence'] as String? ?? '';
        final type = (sentences['sentence_type'] as num?)?.toInt() ?? 0;
        if (text.isNotEmpty) onResult(OnlineAsrResult(text, type == 1));
      }
      if ((m['final'] as num?)?.toInt() == 1) {
        log('腾讯云: final=1 识别结束');
      }
    } catch (e) {
      log('腾讯云结果解析失败: $e');
    }
  }

  @override
  void feed(Float32List samples) {
    if (!connected || _channel == null) return;
    _channel!.sink.add(_pcm16(samples));
  }

  @override
  void finish() {
    if (!connected || _channel == null) return;
    _channel!.sink.add(jsonEncode({'type': 'end'}));
    log('腾讯云 end 已发送');
  }

  @override
  void dispose() {
    connected = false;
    _sub?.cancel();
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }
}

// ---------------------------------------------------------------------------
// Xfyun rtasr (standard version)
// signa = base64(HmacSHA1(MD5(appid + ts), apiKey))
// ---------------------------------------------------------------------------

class XfyunAsr extends AsrProvider {
  final String appId;
  final String apiKey;
  final String lang;

  IOWebSocketChannel? _channel;
  StreamSubscription? _sub;

  XfyunAsr({
    required this.appId,
    required this.apiKey,
    required this.lang,
    required super.onResult,
    required super.onFallback,
    super.onDiag,
  });

  @override
  Future<bool> connect() async {
    try {
      final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      final md5Hex = md5.convert(utf8.encode('$appId$ts')).toString();
      final signa = _b64HmacSha1(apiKey, md5Hex);
      final uri = Uri.parse(
        'wss://rtasr.xfyun.cn/v1/ws?appid=$appId&ts=$ts'
        '&signa=${Uri.encodeComponent(signa)}&lang=$lang',
      );
      final ready = Completer<bool>();
      _channel = IOWebSocketChannel.connect(uri, connectTimeout: const Duration(seconds: 8));
      await _channel!.ready.timeout(const Duration(seconds: 8));
      _sub = _channel!.stream.listen(
        (message) => _onMessage(message, ready),
        onError: (e) {
          log('讯飞消息错误: $e');
          connected = false;
          onFallback('讯飞ASR错误: $e');
        },
        onDone: () {
          log('讯飞服务端关闭连接');
          connected = false;
        },
        cancelOnError: false,
      );
      final ok = await ready.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => false,
      );
      if (!ok) {
        log('讯飞: 未收到 started');
        onFallback('讯飞ASR握手超时');
        return false;
      }
      connected = true;
      log('讯飞: started，lang=$lang');
      return true;
    } catch (e) {
      log('讯飞连接失败: $e');
      connected = false;
      onFallback('讯飞ASR连接失败: $e');
      return false;
    }
  }

  void _onMessage(dynamic message, Completer<bool> ready) {
    if (message is! String) return;
    try {
      final m = jsonDecode(message) as Map<String, dynamic>;
      final action = m['action'] as String? ?? '';
      final code = m['code'] as String? ?? '';
      if (action == 'error' || (code.isNotEmpty && code != '0')) {
        log('讯飞错误 code=$code ${m['desc'] ?? ''}');
        onFallback('讯飞ASR错误($code): ${m['desc'] ?? ''}');
        return;
      }
      if (action == 'started') {
        if (!ready.isCompleted) ready.complete(true);
        return;
      }
      if (action != 'result') return;
      final rawData = m['data'] as String? ?? '';
      final decoded = _decodeXfData(rawData);
      if (decoded.isEmpty) {
        log('讯飞: data 解码失败');
        return;
      }
      final inner = jsonDecode(decoded) as Map<String, dynamic>;
      // Standard version: cn.st.rt[].ws[].cw[].w ; type "0"=final "1"=interim
      final node = (inner['cn'] as Map<String, dynamic>?)?['st'] ??
          (inner['en'] as Map<String, dynamic>?)?['st'];
      if (node is! Map) return;
      final type = node['type']?.toString() ?? '1';
      final rt = node['rt'] as List<dynamic>? ?? [];
      final buf = StringBuffer();
      for (final r in rt) {
        if (r is! Map) continue;
        final ws = r['ws'] as List<dynamic>? ?? [];
        for (final w in ws) {
          if (w is! Map) continue;
          final cw = w['cw'] as List<dynamic>? ?? [];
          for (final c in cw) {
            if (c is Map) buf.write(c['w'] as String? ?? '');
          }
        }
      }
      final text = buf.toString().trim();
      if (text.isNotEmpty) onResult(OnlineAsrResult(text, type == '0'));
    } catch (e) {
      log('讯飞结果解析失败: $e');
    }
  }

  @override
  void feed(Float32List samples) {
    if (!connected || _channel == null) return;
    _channel!.sink.add(_pcm16(samples));
  }

  @override
  void finish() {
    if (!connected || _channel == null) return;
    // End marker is a binary frame containing the UTF-8 bytes of {"end": true}
    _channel!.sink.add(utf8.encode('{"end": true}'));
    log('讯飞 end 已发送');
  }

  @override
  void dispose() {
    connected = false;
    _sub?.cancel();
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }
}

// ---------------------------------------------------------------------------
// Unified facade — keeps the rest of the app provider-agnostic
// ---------------------------------------------------------------------------

class OnlineAsr {
  final AsrProvider _provider;

  OnlineAsr({
    required AsrSettings settings,
    required void Function(OnlineAsrResult) onResult,
    required void Function(String) onFallback,
    void Function(String)? onDiag,
  }) : _provider = _create(
          settings,
          onResult,
          (m) => onFallback(_redact(m)),
          onDiag,
        );

  static AsrProvider _create(
    AsrSettings s,
    void Function(OnlineAsrResult) onResult,
    void Function(String) onFallback,
    void Function(String)? onDiag,
  ) {
    final tag = '[${s.provider}] ';
    void log(String m) => onDiag?.call('$tag$m');
    switch (s.provider) {
      case 'aliyun':
        final key = s.appKeyFor(s.language);
        log('识别语言=${s.language}，使用 Appkey=${key.isEmpty ? '(未配置)' : '${key.substring(0, key.length < 8 ? key.length : 8)}…'}');
        return AliyunAsr(
          appKey: key,
          accessKeyId: s.apiKey.trim(),
          accessKeySecret: s.secretKey.trim(),
          onResult: onResult,
          onFallback: onFallback,
          onDiag: log,
        );
      case 'tencent':
        return TencentAsr(
          appId: s.appId.trim(),
          secretId: s.apiKey.trim(),
          secretKey: s.secretKey.trim(),
          engineModel: s.model.trim().isEmpty ? '16k_zh_en_2.0' : s.model.trim(),
          onResult: onResult,
          onFallback: onFallback,
          onDiag: log,
        );
      case 'xfyun':
        return XfyunAsr(
          appId: s.appId.trim(),
          apiKey: s.apiKey.trim(),
          lang: s.language.trim().isEmpty ? 'cn' : s.language.trim(),
          onResult: onResult,
          onFallback: onFallback,
          onDiag: log,
        );
      case 'baidu':
      default:
        return BaiduAsr(
          apiKey: s.apiKey.trim(),
          accessToken: s.accessToken.trim(),
          model: s.model.trim().isEmpty ? 'qianfan-asr-v1' : s.model.trim(),
          onResult: onResult,
          onFallback: onFallback,
          onDiag: log,
        );
    }
  }

  bool get isConnected => _provider.connected;

  Future<bool> connect() => _provider.connect();

  void feed(Float32List samples) => _provider.feed(samples);

  void finish() => _provider.finish();

  void dispose() => _provider.dispose();
}
