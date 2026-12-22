import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

// Lightweight at-rest obfuscation for API keys. This is NOT cryptographic
// encryption — it only stops casual file inspection; a rooted device can
// still recover the values. A Keystore-backed solution would need a new
// plugin, which this build deliberately avoids (Gradle offline constraint).
const _obfMarker = 'obf:';
const _obfSalt = 'rt_subtitle_v3';

String _hide(String plain) {
  if (plain.isEmpty) return '';
  final bytes = utf8.encode(plain);
  final masked = List<int>.generate(
    bytes.length,
    (i) => bytes[i] ^ _obfSalt.codeUnitAt(i % _obfSalt.length),
  );
  return '$_obfMarker${base64.encode(masked)}';
}

String _reveal(String stored) {
  if (stored.isEmpty) return '';
  if (!stored.startsWith(_obfMarker)) return stored; // legacy plaintext
  try {
    final raw = base64.decode(stored.substring(_obfMarker.length));
    final bytes = List<int>.generate(
      raw.length,
      (i) => raw[i] ^ _obfSalt.codeUnitAt(i % _obfSalt.length),
    );
    return utf8.decode(bytes);
  } catch (_) {
    return '';
  }
}

/// Translation API settings. Exposed in the UI so the user can point the app
/// at any HTTP translation endpoint without a rebuild.
///
/// [urlTemplate] supports placeholders:
///   {q}     -> URL-encoded source text
///   {from}  -> source language code
///   {to}    -> target language code
///   {key}   -> apiKey value
///   {email} -> MyMemory "de" email for a higher free quota
///
/// [resultPath] is a dot-separated path into the JSON response, e.g.
/// "responseData.translatedText" for MyMemory, or "data.trans" for Youdao.
/// Numeric segments index into JSON arrays, e.g. "0.0.0" for Google.
/// Leave it empty to treat the whole response body as plain text.
///
/// [provider] selects the request protocol:
///   generic   -> URL template + GET/POST form (MyMemory, Google, custom)
///   microsoft -> Azure Translator F0: region endpoint, subscription-key
///                header, JSON body [{"text":...}] (urlTemplate ignored)
///   baidu     -> Baidu General Translation API: appId + MD5 sign with salt
///                (urlTemplate ignored)
///
/// [region] is the Azure resource region used by the microsoft provider,
/// e.g. "eastasia" / "japaneast" / "westus".
/// [appId] is the Baidu Translate APPID used by the baidu provider.
class TranslateSettings {
  String name;
  String provider; // generic / microsoft / baidu
  String region; // Azure region for microsoft
  String appId; // Baidu APPID for baidu
  String urlTemplate;
  String resultPath;
  String apiKey;
  String email;
  String from;
  String to;
  String method; // GET or POST (generic only)

  TranslateSettings({
    this.name = 'MyMemory（免费）',
    this.provider = 'generic',
    this.region = 'eastasia',
    this.appId = '',
    this.urlTemplate =
        'https://api.mymemory.translated.net/get?q={q}&langpair={from}|{to}&de={email}',
    this.resultPath = 'responseData.translatedText',
    this.apiKey = '',
    this.email = '',
    this.from = 'en',
    this.to = 'zh-CN',
    this.method = 'GET',
  });

  TranslateSettings copyWith({
    String? name,
    String? provider,
    String? region,
    String? appId,
    String? urlTemplate,
    String? resultPath,
    String? apiKey,
    String? email,
    String? from,
    String? to,
    String? method,
  }) => TranslateSettings(
        name: name ?? this.name,
        provider: provider ?? this.provider,
        region: region ?? this.region,
        appId: appId ?? this.appId,
        urlTemplate: urlTemplate ?? this.urlTemplate,
        resultPath: resultPath ?? this.resultPath,
        apiKey: apiKey ?? this.apiKey,
        email: email ?? this.email,
        from: from ?? this.from,
        to: to ?? this.to,
        method: method ?? this.method,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'provider': provider,
        'region': region,
        'appId': appId,
        'urlTemplate': urlTemplate,
        'resultPath': resultPath,
        'apiKey': _hide(apiKey),
        'email': email,
        'from': from,
        'to': to,
        'method': method,
      };

  factory TranslateSettings.fromJson(Map<String, dynamic> m) => TranslateSettings(
        name: m['name'] ?? 'MyMemory（免费）',
        // Old saved configs have no provider/region -> stay on generic path.
        provider: m['provider'] ?? 'generic',
        region: m['region'] ?? 'eastasia',
        appId: m['appId'] ?? '',
        urlTemplate: m['urlTemplate'] ??
            'https://api.mymemory.translated.net/get?q={q}&langpair={from}|{to}&de={email}',
        resultPath: m['resultPath'] ?? 'responseData.translatedText',
        apiKey: _reveal(m['apiKey'] ?? ''),
        email: m['email'] ?? '',
        from: m['from'] ?? 'en',
        to: m['to'] ?? 'zh-CN',
        method: m['method'] ?? 'GET',
      );

  /// Language codes offered in the UI. Maps to the API's {from}/{to}.
  static const Map<String, String> languages = {
    '英语': 'en',
    '韩语': 'ko',
    '日语': 'ja',
    '中文（简体）': 'zh-CN',
    '中文（繁体）': 'zh-TW',
    '法语': 'fr',
    '德语': 'de',
    '西班牙语': 'es',
    '俄语': 'ru',
  };

  /// A few ready-made presets offered in the UI.
  static final List<TranslateSettings> presets = [
    TranslateSettings(
      name: 'MyMemory（免费）',
      urlTemplate:
          'https://api.mymemory.translated.net/get?q={q}&langpair={from}|{to}&de={email}',
      resultPath: 'responseData.translatedText',
      from: 'en',
      to: 'zh-CN',
    ),
    TranslateSettings(
      name: '微软 Translator（F0 免费）',
      provider: 'microsoft',
      region: 'eastasia',
      resultPath: '0.translations.0.text',
      method: 'POST',
      from: 'en',
      to: 'zh-CN',
    ),
    TranslateSettings(
      name: '百度翻译（需 APPID/密钥）',
      provider: 'baidu',
      resultPath: 'trans_result.0.dst',
      method: 'GET',
      from: 'en',
      to: 'zh-CN',
    ),
    TranslateSettings(
      name: 'Google（非官方）',
      urlTemplate:
          'https://translate.googleapis.com/translate_a/single?client=gtx&sl={from}&tl={to}&dt=t&q={q}',
      resultPath: '0.0.0',
      from: 'en',
      to: 'zh-CN',
    ),
    TranslateSettings(
      name: '有道（需 key）',
      urlTemplate:
          'https://openapi.youdao.com/api?q={q}&from={from}&to={to}&appKey={key}',
      resultPath: 'translation.0',
      from: 'en',
      to: 'zh-CN',
    ),
  ];
}

/// Subtitle overlay appearance settings. Pushed to the native service at
/// runtime through a method channel, so changes apply immediately.
class SubtitleStyle {
  double fontSize; // sp
  int textColorARGB;
  int bgColorARGB;
  double lineSpacing; // multiplier
  String fontFamily; // normal / serif / monospace / bold

  SubtitleStyle({
    this.fontSize = 17,
    this.textColorARGB = 0xFFFFFFFF,
    this.bgColorARGB = 0xB2000000,
    this.lineSpacing = 1.15,
    this.fontFamily = 'normal',
  });

  SubtitleStyle copyWith({
    double? fontSize,
    int? textColorARGB,
    int? bgColorARGB,
    double? lineSpacing,
    String? fontFamily,
  }) => SubtitleStyle(
        fontSize: fontSize ?? this.fontSize,
        textColorARGB: textColorARGB ?? this.textColorARGB,
        bgColorARGB: bgColorARGB ?? this.bgColorARGB,
        lineSpacing: lineSpacing ?? this.lineSpacing,
        fontFamily: fontFamily ?? this.fontFamily,
      );

  Map<String, dynamic> toJson() => {
        'fontSize': fontSize,
        'textColorARGB': textColorARGB,
        'bgColorARGB': bgColorARGB,
        'lineSpacing': lineSpacing,
        'fontFamily': fontFamily,
      };

  factory SubtitleStyle.fromJson(Map<String, dynamic> m) => SubtitleStyle(
        fontSize: (m['fontSize'] as num?)?.toDouble() ?? 17,
        textColorARGB: (m['textColorARGB'] as num?)?.toInt() ?? 0xFFFFFFFF,
        bgColorARGB: (m['bgColorARGB'] as num?)?.toInt() ?? 0xB2000000,
        lineSpacing: (m['lineSpacing'] as num?)?.toDouble() ?? 1.15,
        fontFamily: m['fontFamily'] ?? 'normal',
      );

  Map<String, dynamic> toChannelArgs() => {
        'fontSize': fontSize,
        'textColor': textColorARGB,
        'bgColor': bgColorARGB,
        'lineSpacing': lineSpacing,
        'fontFamily': fontFamily,
      };
}

/// Online ASR settings. One settings object covers all supported providers;
/// each provider reads only the credential fields it needs.
///
/// Per-language guidance for configuring an Alibaba NLS project.
/// NLS binds the ASR model to a project and its Appkey; see [AsrSettings.appKeys].
class AliyunModelGuide {
  final String label; // e.g. 日语
  final String model; // model to pick in the console, e.g. 日语 16 kHz 模型
  final String projectName; // suggested project name, e.g. subtitle-ja
  final String sample; // sentence to test in the console's right-hand panel

  const AliyunModelGuide(this.label, this.model, this.projectName, this.sample);
}

/// [provider]:
///   baidu   -> apiKey (Bearer) or accessToken
///   aliyun  -> appKeys[language] / appId (project Appkey) + apiKey (AccessKey ID)
///              + secretKey (AccessKey Secret)
///   tencent -> appId (AppID) + apiKey (SecretId) + secretKey (SecretKey)
///   xfyun   -> appId (AppID) + apiKey (APIKey)
///
/// Alibaba NLS ties the recognition model to the project Appkey and cannot
/// switch models via an API parameter, so [appKeys] stores one Appkey per
/// recognition language (e.g. 'en', 'ja', 'ko'). [appProjectUrls] optionally
/// stores the browser URL of each language's project-details page so the UI can
/// jump straight to that project. [appId] remains as the legacy/default fallback
/// for older configs and other providers.
///
/// [mode]: auto -> try online, fall back to local on failure
///         online -> online only, no local fallback
///         local  -> local English model only
class AsrSettings {
  String provider; // baidu / aliyun / tencent / xfyun
  String mode; // auto / online / local
  String apiKey;
  String accessToken;
  String secretKey;
  String appId;
  Map<String, String> appKeys; // language code -> Alibaba project Appkey
  Map<String, String> appProjectUrls; // language code -> console project URL
  String model;
  String language; // language code hint, e.g. en / ja / ko / zh

  AsrSettings({
    this.provider = 'baidu',
    this.mode = 'auto',
    this.apiKey = '',
    this.accessToken = '',
    this.secretKey = '',
    this.appId = '',
    Map<String, String>? appKeys,
    Map<String, String>? appProjectUrls,
    this.model = 'qianfan-asr-v1',
    this.language = 'en',
  })  : appKeys = appKeys ?? const {},
        appProjectUrls = appProjectUrls ?? const {};

  /// Console model / project guidance for a recognition language.
  static const Map<String, AliyunModelGuide> aliyunModels = {
    'en': AliyunModelGuide('英语', '英语 16 kHz 模型（如「英语-通用」）', 'subtitle-en',
        'Hello, this is a test of English speech recognition.'),
    'ja': AliyunModelGuide('日语', '日语 16 kHz 模型', 'subtitle-ja',
        '今日はいい天気ですね。'),
    'ko': AliyunModelGuide('韩语', '韩语 16 kHz 模型', 'subtitle-ko',
        '오늘 날씨가 좋네요.'),
    'zh-cn': AliyunModelGuide('中文（简体）', '中文普通话 16 kHz 模型', 'subtitle-zh',
        '我们开始吧。'),
    'zh-tw': AliyunModelGuide('中文（繁体）', '中文普通话 16 kHz 模型', 'subtitle-zh-tw',
        '我們開始吧。'),
    'fr': AliyunModelGuide('法语', '法语 16 kHz 模型', 'subtitle-fr',
        'Bonjour, ceci est un test.'),
    'de': AliyunModelGuide('德语', '德语 16 kHz 模型', 'subtitle-de',
        'Hallo, das ist ein Test.'),
    'es': AliyunModelGuide('西班牙语', '西班牙语 16 kHz 模型', 'subtitle-es',
        'Hola, esto es una prueba.'),
    'ru': AliyunModelGuide('俄语', '俄语 16 kHz 模型', 'subtitle-ru',
        'Привет, это проверка.'),
  };

  static AliyunModelGuide aliyunGuideFor(String language) {
    final k = language.trim().toLowerCase();
    return aliyunModels[k] ??
        AliyunModelGuide(language, '$language 16 kHz 模型', 'subtitle-$k',
            'Hello, this is a test.');
  }

  /// Appkey to use for [language] on Alibaba NLS. Per-language keys win.
  /// [appId] is only used as a fallback for legacy single-Appkey configs that
  /// have no per-language map yet — once per-language keys are in use, never
  /// silently reuse a wrong-language project (that yields homophone garbage).
  String appKeyFor(String language) {
    final k = language.trim().toLowerCase();
    final v = (appKeys[k] ?? '').trim();
    if (v.isNotEmpty) return v;
    return appKeys.isEmpty ? appId.trim() : '';
  }

  /// Return a copy with the Appkey for [language] set to [key]. Clearing the
  /// key removes that language's entry so the fallback applies again.
  AsrSettings withAppKey(String language, String key) {
    final k = language.trim().toLowerCase();
    final next = Map<String, String>.from(appKeys);
    final v = key.trim();
    if (v.isEmpty) {
      next.remove(k);
    } else {
      next[k] = v;
    }
    return copyWith(appKeys: next);
  }

  /// Optional console project-details URL for [language] on Alibaba NLS.
  String projectUrlFor(String language) =>
      (appProjectUrls[language.trim().toLowerCase()] ?? '').trim();

  /// Return a copy with the console project URL for [language] set to [url].
  AsrSettings withProjectUrl(String language, String url) {
    final k = language.trim().toLowerCase();
    final next = Map<String, String>.from(appProjectUrls);
    final v = url.trim();
    if (v.isEmpty) {
      next.remove(k);
    } else {
      next[k] = v;
    }
    return copyWith(appProjectUrls: next);
  }

  /// Default engine model for a provider, shown as a placeholder in the UI.
  static String defaultModel(String provider) => switch (provider) {
        'tencent' => '16k_zh_en_2.0',
        _ => 'qianfan-asr-v1',
      };

  AsrSettings copyWith({
    String? provider,
    String? mode,
    String? apiKey,
    String? accessToken,
    String? secretKey,
    String? appId,
    Map<String, String>? appKeys,
    Map<String, String>? appProjectUrls,
    String? model,
    String? language,
  }) => AsrSettings(
        provider: provider ?? this.provider,
        mode: mode ?? this.mode,
        apiKey: apiKey ?? this.apiKey,
        accessToken: accessToken ?? this.accessToken,
        secretKey: secretKey ?? this.secretKey,
        appId: appId ?? this.appId,
        appKeys: appKeys ?? this.appKeys,
        appProjectUrls: appProjectUrls ?? this.appProjectUrls,
        model: model ?? this.model,
        language: language ?? this.language,
      );

  Map<String, dynamic> toJson() => {
        'provider': provider,
        'mode': mode,
        'apiKey': _hide(apiKey),
        'accessToken': _hide(accessToken),
        'secretKey': _hide(secretKey),
        'appId': appId,
        'appKeys': appKeys,
        'appProjectUrls': appProjectUrls,
        'model': model,
        'language': language,
      };

  factory AsrSettings.fromJson(Map<String, dynamic> m) {
    Map<String, String> parseMap(dynamic raw) {
      final out = <String, String>{};
      if (raw is Map) {
        raw.forEach((k, v) {
          final code = k.toString().trim().toLowerCase();
          final val = v.toString().trim();
          if (code.isNotEmpty && val.isNotEmpty) out[code] = val;
        });
      }
      return out;
    }

    return AsrSettings(
      provider: m['provider'] ?? 'baidu',
      mode: m['mode'] ?? 'auto',
      apiKey: _reveal(m['apiKey'] ?? ''),
      accessToken: _reveal(m['accessToken'] ?? ''),
      secretKey: _reveal(m['secretKey'] ?? ''),
      appId: m['appId'] ?? '',
      appKeys: parseMap(m['appKeys']),
      appProjectUrls: parseMap(m['appProjectUrls']),
      model: m['model'] ?? 'qianfan-asr-v1',
      language: m['language'] ?? 'en',
    );
  }

  /// Credentials required by the currently selected provider.
  bool get hasCredential {
    final p = provider.trim();
    switch (p) {
      case 'aliyun':
        return appKeyFor(language).isNotEmpty &&
            apiKey.trim().isNotEmpty &&
            secretKey.trim().isNotEmpty;
      case 'tencent':
        return appId.trim().isNotEmpty &&
            apiKey.trim().isNotEmpty &&
            secretKey.trim().isNotEmpty;
      case 'xfyun':
        return appId.trim().isNotEmpty && apiKey.trim().isNotEmpty;
      case 'baidu':
      default:
        return apiKey.trim().isNotEmpty || accessToken.trim().isNotEmpty;
    }
  }

  /// Human-readable label for the API key field in the UI.
  String get apiKeyLabel {
    switch (provider.trim()) {
      case 'aliyun':
        return 'AccessKey ID（阿里云）';
      case 'tencent':
        return 'SecretId（腾讯云）';
      case 'xfyun':
        return 'APIKey（讯飞）';
      case 'baidu':
      default:
        return 'API Key（百度智能云，Bearer 鉴权）';
    }
  }
}

/// Where to check for app updates: a GitHub repository whose Releases hold the
/// APK. The repository must be public so the app can read Releases without a
/// token.
class UpdateSettings {
  String platform; // gitee / github
  String owner; // user / org, e.g. "zyhlalala123"
  String repo; // repository name, e.g. "simultaneous-interpretation"

  UpdateSettings({
    this.platform = 'github',
    this.owner = 'zyhlalala123',
    this.repo = 'simultaneous-interpretation',
  });

  bool get configured => owner.trim().isNotEmpty && repo.trim().isNotEmpty;

  UpdateSettings copyWith({String? platform, String? owner, String? repo}) =>
      UpdateSettings(
        platform: platform ?? this.platform,
        owner: owner ?? this.owner,
        repo: repo ?? this.repo,
      );

  Map<String, dynamic> toJson() => {
        'platform': platform,
        'owner': owner,
        'repo': repo,
      };

  factory UpdateSettings.fromJson(Map<String, dynamic> m) => UpdateSettings(
        platform: m['platform'] ?? 'github',
        owner: m['owner'] ?? 'zyhlalala123',
        repo: m['repo'] ?? 'simultaneous-interpretation',
      );
}

/// File-backed store for both settings groups. Uses path_provider (already a
/// dependency) instead of shared_preferences to avoid pulling in a plugin whose
/// Gradle build needs network access.
class AppSettings {
  static const _kTranslate = 'translate_settings.json';
  static const _kStyle = 'subtitle_style.json';
  static const _kAsr = 'asr_settings.json';
  static const _kUpdate = 'update_settings.json';

  static Directory? _dir;

  static Future<void> init() async {
    _dir ??= await getApplicationDocumentsDirectory();
  }

  static Future<File> _file(String name) async => File('${_dir!.path}/$name');

  static TranslateSettings loadTranslate() {
    try {
      final f = _fileSync(_kTranslate);
      if (f == null || !f.existsSync()) return TranslateSettings();
      return TranslateSettings.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {
      return TranslateSettings();
    }
  }

  static Future<void> saveTranslate(TranslateSettings s) async {
    final f = await _file(_kTranslate);
    await f.writeAsString(jsonEncode(s.toJson()));
  }

  static SubtitleStyle loadStyle() {
    try {
      final f = _fileSync(_kStyle);
      if (f == null || !f.existsSync()) return SubtitleStyle();
      return SubtitleStyle.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {
      return SubtitleStyle();
    }
  }

  static Future<void> saveStyle(SubtitleStyle s) async {
    final f = await _file(_kStyle);
    await f.writeAsString(jsonEncode(s.toJson()));
  }

  static AsrSettings loadAsr() {
    try {
      final f = _fileSync(_kAsr);
      if (f == null || !f.existsSync()) return AsrSettings();
      return AsrSettings.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {
      return AsrSettings();
    }
  }

  static Future<void> saveAsr(AsrSettings s) async {
    final f = await _file(_kAsr);
    await f.writeAsString(jsonEncode(s.toJson()));
  }

  static UpdateSettings loadUpdate() {
    try {
      final f = _fileSync(_kUpdate);
      if (f == null || !f.existsSync()) return UpdateSettings();
      final s = UpdateSettings.fromJson(
          jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
      // One-time migration: users upgrading from the abandoned Gitee build
      // still have gitee/zhus-horizon stored, or the short-lived repo name "-".
      // Neither points at the active release repo any more.
      if (s.platform == 'gitee' || s.repo == '-') return UpdateSettings();
      return s;
    } catch (_) {
      return UpdateSettings();
    }
  }

  static Future<void> saveUpdate(UpdateSettings s) async {
    final f = await _file(_kUpdate);
    await f.writeAsString(jsonEncode(s.toJson()));
  }

  static File? _fileSync(String name) {
    if (_dir == null) return null;
    return File('${_dir!.path}/$name');
  }
}
