import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'settings.dart';

/// Info about a newer release found on GitHub Releases.
class ReleaseInfo {
  final String version; // tag_name, e.g. v1.0.1
  final String apkUrl; // browser_download_url of the .apk asset
  final String digest; // GitHub asset digest, "sha256:<hex>", empty if absent
  final int versionCode; // parsed from tag; 0 if unknown
  final String notes; // release body (trimmed)

  ReleaseInfo({
    required this.version,
    required this.apkUrl,
    required this.digest,
    required this.versionCode,
    required this.notes,
  });
}

/// Self-update client: checks the latest GitHub Release, downloads the APK and
/// hands it to the system installer through a native MethodChannel.
///
/// No new Flutter dependency is introduced — http + path_provider are already
/// used by the translation layer, and installation is a few native lines.
class Updater {
  static const MethodChannel _ch = MethodChannel('com.realtime_subtitle/control');
  final http.Client _client = http.Client();

  /// {versionName, versionCode} of the currently installed APK.
  Future<Map<String, dynamic>> appVersion() async {
    final m = await _ch.invokeMethod<Map<dynamic, dynamic>>('getAppVersion');
    if (m == null) return {'versionName': '', 'versionCode': 0};
    return {
      'versionName': (m['versionName'] ?? '').toString(),
      'versionCode': (m['versionCode'] as num?)?.toInt() ?? 0,
    };
  }

  Future<bool> canInstallUnknown() async =>
      await _ch.invokeMethod<bool>('canInstallUnknown') ?? false;

  Future<bool> requestInstallPermission() async =>
      await _ch.invokeMethod<bool>('requestInstallPermission') ?? false;

  /// Query the platform's "latest release" API.
  /// Gitee: https://gitee.com/api/v5/repos/{owner}/{repo}/releases/latest
  /// GitHub: https://api.github.com/repos/{owner}/{repo}/releases/latest
  /// The two use different attachment field names (attachments vs assets), so
  /// both are accepted. Returns null when there is no release or it fails.
  Future<ReleaseInfo?> checkLatest(UpdateSettings s) async {
    if (!s.configured) return null;
    final owner = s.owner.trim();
    final repo = s.repo.trim();
    final platform = s.platform;
    final apiBase = platform == 'gitee'
        ? 'https://gitee.com/api/v5/repos'
        : 'https://api.github.com/repos';
    final uri = Uri.parse('$apiBase/$owner/$repo/releases/latest');
    try {
      final resp = await _client
          .get(
            uri,
            headers: {
              'Accept': 'application/json',
              'User-Agent': 'realtime-subtitle-updater',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) return null;

      final dynamic decoded = jsonDecode(resp.body);
      if (decoded is! Map) return null;

      final tag = (decoded['tag_name'] ?? '').toString();
      if (tag.isEmpty) return null;

      String apkUrl = '';
      String digest = '';
      // Gitee uses "attachments", GitHub uses "assets".
      for (final key in const ['attachments', 'assets']) {
        final list = decoded[key];
        if (list is List) {
          for (final a in list) {
            if (a is! Map) continue;
            final name = (a['name'] ?? '').toString().toLowerCase();
            if (!name.endsWith('.apk')) continue;
            apkUrl = (a['browser_download_url'] ??
                    a['download_url'] ??
                    a['url'] ?? '')
                .toString();
            if (apkUrl.isNotEmpty) {
              digest = (a['digest'] ?? '').toString();
              break;
            }
          }
        }
        if (apkUrl.isNotEmpty) break;
      }
      if (apkUrl.isEmpty) return null;

      return ReleaseInfo(
        version: tag,
        apkUrl: apkUrl,
        digest: digest,
        versionCode: _parseVersionCode(tag),
        notes: (decoded['body'] ?? decoded['description'] ?? '').toString().trim(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Public community GitHub file accelerators (URL-prefix mirrors).
  /// GitHub releases are downloaded through these domestic accelerators only,
  /// because direct github.com is usually blocked/slow on mainland mobile
  /// networks. They can go offline at any time, so all candidates are tried in
  /// order and each is verified against the GitHub API's SHA-256 digest.
  static const List<String> _mirrors = [
    'https://gh-proxy.org/',
    'https://gh-proxy.com/',
    'https://ghproxy.net/',
    'https://ghfast.top/',
    'https://ghproxy.homeboyc.cn/',
    'https://hub.gitmirror.com/',
  ];

  /// Download the APK into the app's cache dir, trying the accelerators in
  /// order, verifying SHA-256 against the GitHub release asset digest.
  /// Returns the local file path.
  Future<String> downloadApk(
    ReleaseInfo info, {
    void Function(int received, int total)? onProgress,
    void Function(String)? onStatus,
  }) async {
    // Application cache dir maps to <cache-path> in file_paths.xml, so the
    // FileProvider can expose it to the system installer.
    final dir = await getApplicationCacheDirectory();
    final target = File('${dir.path}/app-update.apk');
    final candidates = _downloadUrls(info.apkUrl);
    final expected = _sha256Hex(info.digest);
    Object? lastError;

    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      final url = candidate.url;
      final label = candidate.label;
      onStatus?.call('$label（${i + 1}/${candidates.length}）…');
      try {
        if (target.existsSync()) target.deleteSync();
        await _downloadOne(
          url,
          target,
          expectedSha256: expected,
          onProgress: onProgress,
        );
        return target.path;
      } catch (e) {
        lastError = e;
        if (target.existsSync()) {
          try {
            target.deleteSync();
          } catch (_) {}
        }
      }
    }
    throw HttpException('全部下载源均失败: $lastError');
  }

  List<({String url, String label})> _downloadUrls(String apkUrl) {
    final uri = Uri.tryParse(apkUrl);
    final isGitHub = uri != null &&
        (uri.host == 'github.com' ||
            uri.host.endsWith('.github.com') ||
            uri.host == 'objects.githubusercontent.com');
    if (!isGitHub) return [(url: apkUrl, label: '直连')];
    return [
      for (final mirror in _mirrors)
        (
          url: '$mirror$apkUrl',
          label: '国内加速 ${mirror.replaceAll('https://', '').replaceAll('/', '')}',
        ),
    ];
  }

  Future<void> _downloadOne(
    String url,
    File target, {
    String? expectedSha256,
    void Function(int received, int total)? onProgress,
  }) async {
    final request = http.Request('GET', Uri.parse(url))
      ..headers['User-Agent'] = 'realtime-subtitle-updater';
    final response = await _sendFollowingRedirects(request)
        .timeout(const Duration(seconds: 25));
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw HttpException('HTTP ${response.statusCode}');
    }

    final sink = target.openWrite();
    final digestBytes = <int>[];
    final hasher = expectedSha256 == null
        ? null
        : sha256.startChunkedConversion(_ByteSink(digestBytes));
    int received = 0;
    final total = response.contentLength ?? 0;
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        hasher?.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.close();
      hasher?.close();
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      rethrow;
    }
    if (expectedSha256 != null && _hex(digestBytes) != expectedSha256) {
      throw HttpException('SHA256 校验不通过，疑似被篡改');
    }
  }

  String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// package:http's Client.send() does not follow 3xx by itself; GitHub
  /// download URLs redirect to objects.githubusercontent.com.
  Future<http.StreamedResponse> _sendFollowingRedirects(
      http.Request request) async {
    var current = request;
    for (var hops = 0; hops < 6; hops++) {
      final resp = await _client.send(current);
      final location = resp.headers['location'];
      if (resp.statusCode >= 300 &&
          resp.statusCode < 400 &&
          location != null &&
          location.isNotEmpty) {
        await resp.stream.drain<void>();
        final next = current.url.resolve(location);
        current = http.Request(current.method, next)
          ..headers.addAll(request.headers);
        continue;
      }
      return resp;
    }
    throw HttpException('重定向次数过多');
  }

  String? _sha256Hex(String digest) {
    final m = RegExp(r'([0-9a-fA-F]{64})').firstMatch(digest);
    return m?.group(1)?.toLowerCase();
  }

  /// Hand the downloaded APK to the system installer.
  Future<bool> install(String path) async =>
      await _ch.invokeMethod<bool>('installApk', {'path': path}) ?? false;

  /// Compare a GitHub tag (e.g. v1.0.2) against the local version name.
  /// Returns true when the remote version is newer.
  bool isNewer(String remoteTag, String localVersion) {
    final r = _numbers(remoteTag);
    final l = _numbers(localVersion);
    if (r.isEmpty || l.isEmpty) return false;
    for (var i = 0; i < 3; i++) {
      final rv = i < r.length ? r[i] : 0;
      final lv = i < l.length ? l[i] : 0;
      if (rv > lv) return true;
      if (rv < lv) return false;
    }
    return false;
  }

  List<int> _numbers(String s) => RegExp(r'\d+')
      .allMatches(s)
      .map((m) => int.tryParse(m.group(0) ?? '') ?? 0)
      .toList();

  int _parseVersionCode(String tag) {
    final n = _numbers(tag);
    if (n.length < 3) return 0;
    return n[0] * 10000 + n[1] * 100 + n[2];
  }

  void dispose() => _client.close();
}

/// Minimal sink that collects the 32-byte SHA-256 digest produced by
/// [sha256.startChunkedConversion] without buffering the whole APK.
class _ByteSink implements Sink<Digest> {
  final List<int> out;
  _ByteSink(this.out);
  @override
  void add(Digest data) => out.addAll(data.bytes);
  @override
  void close() {}
}
