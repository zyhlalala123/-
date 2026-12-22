import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'settings.dart';

/// Configurable online translation client.
///
/// Request protocols are selected by [TranslateSettings.provider]:
///  - generic   -> URL template + GET/POST form body (MyMemory, Google, custom)
///  - microsoft -> Azure Translator v3 F0: region endpoint, subscription-key
///                header, JSON body [{"text":...}] (urlTemplate is ignored)
///  - baidu     -> Baidu General Translation API: appId + MD5(appid+q+salt+key)
///                (urlTemplate is ignored)
///
/// Response parsing is shared: [TranslateSettings.resultPath] walks the decoded
/// JSON (dot path, numeric segments index lists); empty means plain text.
class TranslationException implements Exception {
  final String message;
  TranslationException(this.message);
  @override
  String toString() => message;
}

class Translator {
  final http.Client _client = http.Client();
  TranslateSettings settings;
  void Function(String)? onDiag;

  Translator({TranslateSettings? settings, this.onDiag})
      : settings = settings ?? TranslateSettings();

  /// Update the active endpoint at runtime.
  void configure(TranslateSettings s) => settings = s;

  /// Translate for live captions: on any failure keep the original caption
  /// visible and report the exact reason through [onDiag].
  Future<String> translate(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '';
    try {
      return await translateStrict(trimmed);
    } on TranslationException catch (e) {
      onDiag?.call('翻译失败: ${e.message}');
      return trimmed;
    } catch (e) {
      onDiag?.call('翻译异常: ${e.runtimeType} $e');
      return trimmed;
    }
  }

  /// Translate and throw [TranslationException] with a concrete reason.
  /// Used by the UI's "test" button so failures are never mistaken for a
  /// service that simply returned the original text.
  Future<String> translateStrict(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '';

    final http.Response response;
    try {
      response = switch (settings.provider) {
        'microsoft' => await _translateMicrosoft(trimmed),
        'baidu' => await _translateBaidu(trimmed),
        _ => await _translateGeneric(trimmed),
      };
    } on TranslationException {
      rethrow;
    } on Exception catch (e) {
      throw TranslationException('请求失败 $e');
    }

    if (response.statusCode != 200) {
      throw TranslationException(
          'HTTP ${response.statusCode} ${_snippet(response.body)}');
    }

    final body = response.body;
    _checkApiError(body);

    final path = settings.resultPath.trim();
    final result = path.isEmpty ? body : _extract(jsonDecode(body), path);
    final cleaned = result
        .replaceAll('MYMEMORY WARNING', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) {
      throw TranslationException('译文为空（path=$path，响应 ${_snippet(body)}）');
    }
    return cleaned;
  }

  /// Baidu returns HTTP 200 with error_code on sign/quota failures; MyMemory
  /// embeds responseStatus/responseDetails in an HTTP 200 JSON body.
  void _checkApiError(String body) {
    final p = settings.provider;
    if (p != 'baidu' && !(p == 'generic' && settings.urlTemplate.contains('mymemory'))) {
      return;
    }
    try {
      final d = jsonDecode(body);
      if (d is! Map) return;
      final errCode = d['error_code'];
      if (errCode != null && errCode.toString() != '0') {
        var msg = '百度错误 $errCode: ${d['error_msg'] ?? ''}';
        if (p == 'baidu') {
          msg += '（实际发送 from=${_baiduLang(settings.from)}, to=${_baiduLang(settings.to)}）';
          if (errCode.toString() == '58001') {
            msg += '；请依次核对：①「总览→我的服务」已开通【通用翻译 API】（不是大模型文本翻译）；'
                '② APPID（纯数字）与密钥来自「开发者信息」同一页且未重置错配；'
                '③「源语言」与识别语言一致（en / ja / ko），「目标语言」选「中文（简体）」';
          }
        }
        throw TranslationException(msg);
      }
      final status = d['responseStatus'];
      if (status != null && status.toString() != '200') {
        throw TranslationException('MyMemory 错误 $status: ${d['responseDetails'] ?? ''}');
      }
    } on TranslationException {
      rethrow;
    } catch (_) {
      // Non-JSON or unexpected shape: let resultPath extraction report it.
    }
  }

  static String _snippet(String s) =>
      s.replaceAll(RegExp(r'\s+'), ' ').trim().substring(0, s.length > 160 ? 160 : s.length);

  /// MyMemory / Google / user-defined endpoints: placeholders in the URL,
  /// form-encoded body for POST. Kept exactly as before for compatibility.
  Future<http.Response> _translateGeneric(String text) async {
    final encoded = Uri.encodeComponent(text);
    var url = settings.urlTemplate
        .replaceAll('{q}', encoded)
        .replaceAll('{from}', settings.from)
        .replaceAll('{to}', settings.to)
        .replaceAll('{key}', settings.apiKey);
    final email = settings.email.trim();
    if (email.isEmpty) {
      // MyMemory rejects an empty "de" value with INVALID EMAIL PROVIDED.
      // Drop the whole parameter so the anonymous quota path keeps working.
      url = url.replaceAll(RegExp(r'&[^&]*\{email\}[^&]*'), '');
    } else {
      url = url.replaceAll('{email}', Uri.encodeComponent(email));
    }
    final uri = Uri.parse(url);

    if (settings.method.toUpperCase() == 'POST') {
      return _client
          .post(
            uri,
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body: {
              'q': text,
              'from': settings.from,
              'to': settings.to,
              if (settings.apiKey.isNotEmpty) 'key': settings.apiKey,
            },
          )
          .timeout(const Duration(seconds: 6));
    }
    return _client.get(uri).timeout(const Duration(seconds: 6));
  }

  /// Azure Translator v3 (F0 free tier). The subscription key goes in a
  /// dedicated header and the source text in a JSON array body — neither can
  /// be expressed with the generic URL-template path, hence the split.
  Future<http.Response> _translateMicrosoft(String text) async {
    final region = settings.region.trim().isEmpty
        ? 'eastasia'
        : settings.region.trim();
    final uri = Uri.https(
      '$region.api.cognitive.microsofttranslator.com',
      '/translate',
      {
        'api-version': '3.0',
        'from': _msLang(settings.from),
        'to': _msLang(settings.to),
      },
    );
    return _client
        .post(
          uri,
          headers: {
            'Ocp-Apim-Subscription-Key': settings.apiKey.trim(),
            'Content-Type': 'application/json',
          },
          body: jsonEncode([{'text': text}]),
        )
        .timeout(const Duration(seconds: 6));
  }

  /// Baidu General Translation API: sign = MD5(appid + q + salt + secret).
  /// The secret is never sent over the wire, only the digest.
  Future<http.Response> _translateBaidu(String text) async {
    final appId = settings.appId.trim();
    final secret = settings.apiKey.trim();
    final from = _baiduLang(settings.from);
    final to = _baiduLang(settings.to);
    if (to.isEmpty || to == 'auto') {
      throw TranslationException('百度目标语言不能为 auto，请选择「中文（简体）」');
    }
    if (from == to) {
      throw TranslationException('百度源语言与目标语言不能相同（$from → $to）');
    }
    final salt = DateTime.now().microsecondsSinceEpoch.toString();
    final sign = md5.convert(utf8.encode('$appId$text$salt$secret')).toString();
    final uri = Uri.https('fanyi-api.baidu.com', '/api/trans/vip/translate', {
      'q': text,
      'from': from,
      'to': to,
      'appid': appId,
      'salt': salt,
      'sign': sign,
    });
    return _client.get(uri).timeout(const Duration(seconds: 6));
  }

  /// Azure uses zh-Hans / zh-Hant where the UI uses zh-CN / zh-TW.
  String _msLang(String code) => switch (code) {
        'zh-CN' => 'zh-Hans',
        'zh-TW' => 'zh-Hant',
        _ => code,
      };

  /// Baidu uses its own language codes, NOT ISO 639-1: ja -> jp, ko -> kor,
  /// fr -> fra, es -> spa, zh-CN -> zh, zh-TW -> cht. Passing ISO codes makes
  /// Baidu reject the language with 58001 INVALID_TO_PARAM.
  String _baiduLang(String code) {
    final k = code.trim().toLowerCase().replaceAll('_', '-');
    return switch (k) {
      'zh' || 'zh-cn' || 'zh-hans' || 'zh-sg' || 'cmn' => 'zh',
      'cht' || 'zh-tw' || 'zh-hk' || 'zh-mo' || 'zh-hant' => 'cht',
      'en' || 'en-us' || 'en-gb' => 'en',
      'ja' || 'jp' || 'ja-jp' => 'jp',
      'ko' || 'kor' || 'ko-kr' => 'kor',
      'fr' || 'fra' || 'fr-fr' => 'fra',
      'es' || 'spa' || 'es-es' => 'spa',
      'de' || 'de-de' => 'de',
      'ru' || 'ru-ru' => 'ru',
      _ => code.trim(),
    };
  }

  /// Walk a dot-separated path through a decoded JSON value. Numeric segments
  /// index into lists; named segments look up map keys.
  String _extract(dynamic root, String path) {
    dynamic cur = root;
    for (final seg in path.split('.')) {
      if (seg.isEmpty) continue;
      if (cur is List) {
        final idx = int.tryParse(seg);
        if (idx == null || idx < 0 || idx >= cur.length) return '';
        cur = cur[idx];
      } else if (cur is Map) {
        cur = cur[seg];
      } else {
        return '';
      }
    }
    if (cur == null) return '';
    return cur.toString();
  }

  void dispose() => _client.close();
}
