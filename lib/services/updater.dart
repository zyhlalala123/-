import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'settings.dart';

/// Info about a newer release found on GitHub Releases.
class ReleaseInfo {
  final String version; // tag_name, e.g. v1.0.1
  final String apkUrl; // browser_download_url of the .apk asset
  final int versionCode; // parsed from tag; 0 if unknown
  final String notes; // release body (trimmed)

  ReleaseInfo({
    required this.version,
    required this.apkUrl,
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
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return null;

      final dynamic decoded = jsonDecode(resp.body);
      if (decoded is! Map) return null;

      final tag = (decoded['tag_name'] ?? '').toString();
      if (tag.isEmpty) return null;

      String apkUrl = '';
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
            if (apkUrl.isNotEmpty) break;
          }
        }
        if (apkUrl.isNotEmpty) break;
      }
      if (apkUrl.isEmpty) return null;

      return ReleaseInfo(
        version: tag,
        apkUrl: apkUrl,
        versionCode: _parseVersionCode(tag),
        notes: (decoded['body'] ?? decoded['description'] ?? '').toString().trim(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Download the APK into the app's external cache dir, reporting progress.
  /// Returns the local file path.
  Future<String> downloadApk(
    ReleaseInfo info, {
    void Function(int received, int total)? onProgress,
  }) async {
    // Application cache dir maps to <cache-path> in file_paths.xml, so the
    // FileProvider can expose it to the system installer.
    final dir = await getApplicationCacheDirectory();
    final target = File('${dir.path}/app-update.apk');
    if (target.existsSync()) target.deleteSync();

    final request = http.Request('GET', Uri.parse(info.apkUrl));
    final response = await _client.send(request).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw HttpException('download failed: ${response.statusCode}');
    }

    final sink = target.openWrite();
    int received = 0;
    final total = response.contentLength ?? 0;
    await for (final chunk in response.stream) {
      sink.add(chunk);
      received += chunk.length;
      onProgress?.call(received, total);
    }
    await sink.close();
    return target.path;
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
