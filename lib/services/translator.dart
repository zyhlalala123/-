import 'dart:convert';

import 'package:http/http.dart' as http;

import 'settings.dart';

/// Configurable online translation client.
///
/// Two request protocols are selected by [TranslateSettings.provider]:
///  - generic   -> URL template + GET/POST form body (MyMemory, Google, custom)
///  - microsoft -> Azure Translator v3 F0: region endpoint, subscription-key
///                header, JSON body [{"text":...}] (urlTemplate is ignored)
///
/// Response parsing is shared: [TranslateSettings.resultPath] walks the decoded
/// JSON (dot path, numeric segments index lists); empty means plain text.
class Translator {
  final http.Client _client = http.Client();
  TranslateSettings settings;

  Translator({TranslateSettings? settings})
      : settings = settings ?? TranslateSettings();

  /// Update the active endpoint at runtime.
  void configure(TranslateSettings s) => settings = s;

  Future<String> translate(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '';

    try {
      final response = settings.provider == 'microsoft'
          ? await _translateMicrosoft(trimmed)
          : await _translateGeneric(trimmed);

      if (response.statusCode != 200) return trimmed;

      final body = response.body;
      final result = settings.resultPath.trim().isEmpty
          ? body
          : _extract(jsonDecode(body), settings.resultPath.trim());
      return result
          .replaceAll('MYMEMORY WARNING', '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
    } catch (_) {
      return trimmed;
    }
  }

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

  /// Azure uses zh-Hans / zh-Hant where the UI uses zh-CN / zh-TW.
  String _msLang(String code) => switch (code) {
        'zh-CN' => 'zh-Hans',
        'zh-TW' => 'zh-Hant',
        _ => code,
      };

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
