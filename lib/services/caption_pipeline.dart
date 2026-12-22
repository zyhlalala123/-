import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'asr_engine.dart';
import 'online_asr.dart';
import 'settings.dart';
import 'translator.dart';

/// One finalized subtitle sentence, kept for a rolling window.
class _CaptionEntry {
  final String original;
  String translated;
  final DateTime at;
  _CaptionEntry(this.original, this.at) : translated = '';
}

/// Glues together: native audio event stream -> ASR -> translation -> overlay.
class CaptionPipeline {
  static const MethodChannel _control = MethodChannel('com.realtime_subtitle/control');
  static const EventChannel _audio = EventChannel('com.realtime_subtitle/audio');

  final AsrEngine _asr = AsrEngine();
  final Translator _translator;
  StreamSubscription? _audioSub;
  OnlineAsr? _onlineAsr;
  AsrSettings _asrSettings = AsrSettings();
  String _asrStatus = '本地英文'; // shown in UI: which engine is active
  bool _usingOnline = false;

  final void Function(String source, String translated, bool endpoint) onCaption;
  final void Function(String error) onError;
  final void Function(bool running) onStateChanged;

  bool _running = false;
  String _lastSource = '';

  // Translation cache: TV dialogue repeats lines a lot, so translate each
  // unique line once and reuse it. Bounded so a long session cannot grow it.
  final Map<String, String> _translationCache = {};

  // Rolling subtitle wall: keep finalized sentences for a window of time.
  static const Duration _keepWindow = Duration(seconds: 30);
  static const Duration _denseGap = Duration(milliseconds: 1500);
  final List<_CaptionEntry> _entries = [];
  Timer? _pruneTimer;

  // The ASR sometimes fires an endpoint on a tiny pause and emits a fragment
  // like "this." or "i." Hold such short fragments and merge them into the
  // next finalized sentence, so they translate with context instead of
  // becoming standalone garbage like "反" / "我".
  static const int _minWords = 4;
  String _pendingFragment = '';
  DateTime? _pendingAt;

  // Diagnostics: how much audio actually reached Dart, and how loud it was.
  int audioChunks = 0;
  int audioBytes = 0;
  double audioPeak = 0.0;
  final List<String> _nativeLog = [];

  CaptionPipeline({
    required this.onCaption,
    required this.onError,
    required this.onStateChanged,
    TranslateSettings? translateSettings,
  }) : _translator = Translator(settings: translateSettings) {
    _translator.onDiag = _log;
    _control.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onCaptureState':
          final started = call.arguments as bool? ?? false;
          if (started) {
            // Authorization succeeded. The system auth dialog detaches the
            // FlutterView and cancels the EventChannel, so re-subscribe and
            // restore state here before audio starts flowing from the service.
            _running = true;
            _subscribeAudio();
            onStateChanged(true);
          } else if (_running) {
            stop();
          }
          break;
        case 'onError':
          onError(call.arguments as String? ?? '未知错误');
          break;
        case 'onDiag':
          _nativeLog.add(call.arguments as String? ?? '');
          if (_nativeLog.length > 40) _nativeLog.removeAt(0);
          break;
      }
    });
  }

  bool get isRunning => _running;

  /// Append a diagnostic line with a hard cap so a long session cannot grow
  /// the buffer without bound (used by all ASR callbacks).
  void _log(String m) {
    _nativeLog.add(m);
    if (_nativeLog.length > 40) _nativeLog.removeAt(0);
  }

  /// Runs a self-check that does not need audio capture. Returns a multi-line
  /// report shown in the UI so a device can be diagnosed without a PC attached.
  Future<String> selfTest() async {
    final buf = StringBuffer();
    buf.writeln('引擎: 开始初始化…');
    try {
      await _asr.init();
      buf.writeln('引擎: 初始化成功 ✅');
    } catch (e) {
      buf.writeln('引擎: 初始化失败 ❌ $e');
      return buf.toString();
    }
    try {
      final silence = Float32List(8000);
      final r = _asr.acceptChunk(silence);
      buf.writeln('解码: 正常 (endpoint=${r['endpoint']})');
    } catch (e) {
      buf.writeln('解码: 失败 ❌ $e');
    }
    return buf.toString();
  }

  /// Retarget the translation endpoint at runtime.
  void applyTranslateSettings(TranslateSettings s) => _translator.configure(s);

  /// Call the configured translation endpoint directly with [text] and return
  /// the raw result (or an error string). Used by the UI's "test" button so
  /// the user can verify an endpoint without starting audio capture.
  Future<String> testTranslate(String text) async {
    if (text.trim().isEmpty) return '请输入要测试的文字';
    try {
      return await _translator.translateStrict(text);
    } catch (e) {
      _log('翻译测试失败: $e');
      return '翻译失败: $e';
    }
  }

  /// Push subtitle appearance to the native overlay immediately.
  Future<void> applyStyle(SubtitleStyle style) async {
    try {
      await _control.invokeMethod('applyStyle', style.toChannelArgs());
    } catch (e) {
      onError('应用字幕样式失败: $e');
    }
  }

  /// Current capture diagnostics, refreshed by the UI on a timer.
  String get diagnostics {
    final buf = StringBuffer();
    buf.writeln('识别引擎: $_asrStatus');
    buf.writeln('音频块: $audioChunks  字节: $audioBytes  峰值: ${audioPeak.toStringAsFixed(4)}');
    buf.writeln('--- 原生日志 ---');
    if (_nativeLog.isEmpty) {
      buf.writeln('(暂无, 点开始后出现)');
    } else {
      for (final line in _nativeLog) {
        buf.writeln(line);
      }
    }
    return buf.toString();
  }

  Future<bool> hasOverlayPermission() async {
    return await _control.invokeMethod<bool>('hasOverlayPermission') ?? false;
  }

  Future<void> requestOverlayPermission() {
    return _control.invokeMethod('requestOverlayPermission');
  }

  /// Open a URL in the system browser (for the announcement's sign-up links).
  Future<bool> openUrl(String url) async {
    try {
      return await _control.invokeMethod<bool>('openUrl', {'url': url}) ?? false;
    } catch (e) {
      onError('打开网址失败: $e');
      return false;
    }
  }

  void _subscribeAudio() {
    _audioSub?.cancel();
    _audioSub = _audio.receiveBroadcastStream().listen(
      _onAudioData,
      onError: (e) => onError('音频流错误: $e'),
    );
  }

  /// Update online-ASR settings. Applied on next start.
  void applyAsrSettings(AsrSettings s) => _asrSettings = s;

  /// Which engine is currently active (for the UI status line).
  String get asrStatus => _asrStatus;

  /// Test the online ASR connection without starting audio capture.
  Future<String> testOnlineAsr() async {
    if (!_asrSettings.hasCredential) return '请先填写所选服务商的密钥（见下方说明）';
    final tester = OnlineAsr(
      settings: _asrSettings,
      onResult: (_) {},
      onFallback: (_) {},
      onDiag: (m) => _log(m),
    );
    final ok = await tester.connect();
    final msg = ok ? '在线 ASR 连接成功 ✅' : '在线 ASR 连接失败 ❌（看诊断日志）';
    tester.dispose();
    return msg;
  }

  Future<void> start() async {
    if (_running) return;
    audioChunks = 0;
    audioBytes = 0;
    audioPeak = 0.0;
    _entries.clear();
    _lastSource = '';
    _pendingFragment = '';
    _pendingAt = null;
    _usingOnline = false;

    // Decide which recognizer to use. auto/online try the network first;
    // any failure falls back to the local English model.
    final wantOnline = _asrSettings.mode != 'local' && _asrSettings.hasCredential;
    if (wantOnline) {
      _asrStatus = '在线识别（连接中…）';
      _onlineAsr = OnlineAsr(
        settings: _asrSettings,
        onResult: _onOnlineResult,
        onFallback: _onOnlineFallback,
        onDiag: (m) => _log(m),
      );
      final ok = await _onlineAsr!.connect();
      if (ok) {
        _usingOnline = true;
        _asrStatus = '在线识别（${_asrSettings.language}）';
      } else {
        _onlineAsr?.dispose();
        _onlineAsr = null;
        if (_asrSettings.mode == 'online') {
          onError('在线识别连接失败，且模式为「仅在线」');
          return;
        }
      }
    }

    // Local recognizer: always initialized (needed for fallback and for
    // local-only mode). Cheap enough to keep ready.
    if (!_usingOnline) {
      try {
        await _asr.init();
        _asrStatus = '本地英文识别';
      } catch (e) {
        onError('ASR 初始化失败: $e');
        return;
      }
    }

    _subscribeAudio();
    _pruneTimer?.cancel();
    _pruneTimer = Timer.periodic(const Duration(seconds: 2), (_) => _prune());

    await _control.invokeMethod('startCapture');
    _running = true;
    onStateChanged(true);
    await _updateOverlay('已开始，等待语音…');
  }

  void _onOnlineResult(OnlineAsrResult r) {
    final text = r.text.trim();
    if (text.isEmpty) return;
    if (!r.isFinal) {
      if (text != _lastSource) {
        _lastSource = text;
        _renderWall(partial: text);
      }
    } else {
      _finalize(text);
      _lastSource = '';
    }
  }

  void _onOnlineFallback(String reason) {
    if (!_usingOnline) return;
    _log('降级到本地: $reason');
    _onlineAsr?.dispose();
    _onlineAsr = null;
    _usingOnline = false;
    _asrStatus = '本地英文识别（在线已降级）';
    // Initialize the local recognizer on the spot so capture continues.
    _asr.init().catchError((e) => onError('降级后本地 ASR 初始化失败: $e'));
  }

  void _onAudioData(dynamic data) {
    if (audioChunks < 2) {
      _log('Dart收到音频: type=${data.runtimeType} len=${data is List ? data.length : -1}');
    }
    Float32List samples;
    if (data is Uint8List) {
      // StandardMessageCodec decodes byte[] into a Uint8List VIEW whose
      // offsetInBytes is not guaranteed 2-byte aligned. Copy to offset-0 and
      // read via ByteData to avoid Int16List.view RangeError.
      final bytes = Uint8List.fromList(data);
      final byteData = ByteData.view(bytes.buffer, 0, bytes.lengthInBytes);
      final n = bytes.lengthInBytes ~/ 2;
      samples = Float32List(n);
      for (var i = 0; i < n; i++) {
        samples[i] = byteData.getInt16(i * 2, Endian.little) / 32768.0;
      }
    } else if (data is Float32List) {
      samples = data;
    } else {
      return;
    }

    audioChunks++;
    audioBytes += samples.lengthInBytes;
    // Peak is diagnostic-only; sampling every 16th frame is enough to show
    // whether audio is arriving and avoids scanning every sample every chunk.
    for (var i = 0; i < samples.length; i += 16) {
      final a = samples[i].abs();
      if (a > audioPeak) audioPeak = a;
    }

    if (_usingOnline && _onlineAsr != null) {
      _onlineAsr!.feed(samples);
      return;
    }

    final result = _asr.acceptChunk(samples);
    final text = (result['text'] as String).trim();
    final endpoint = result['endpoint'] as bool;

    if (text.isNotEmpty && text != _lastSource) {
      _lastSource = text;
      // Live preview: show the rolling wall plus the in-progress sentence.
      _renderWall(partial: text);
    }

    if (endpoint && _lastSource.isNotEmpty) {
      _finalize(_lastSource);
      _lastSource = '';
    }
  }

  /// Freeze one sentence into the wall and kick off its translation.
  /// [force] skips the short-fragment hold (used to flush a trailing fragment).
  /// Normalize a sentence for duplicate detection: lowercase, strip spaces
  /// and punctuation so "I know." / "i know" compare equal.
  static String _normKey(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

  /// True when [sentence] repeats one of the last few finalized lines or the
  /// currently held short fragment. Online ASR providers occasionally emit a
  /// final result twice (or re-emit the previous sentence on a pause).
  bool _isDuplicate(String sentence, {bool checkPending = true}) {
    final key = _normKey(sentence);
    if (key.isEmpty) return false;
    final now = DateTime.now();
    // Only suppress a near-identical line emitted within a short moment of
    // the previous one. A deliberate repeat of the same line later in the
    // dialogue must still show up.
    for (var i = _entries.length - 1;
        i >= 0 && i >= _entries.length - 4;
        i--) {
      final e = _entries[i];
      if (now.difference(e.at) > const Duration(seconds: 2)) break;
      if (_normKey(e.original) == key) return true;
    }
    return checkPending &&
        _pendingFragment.isNotEmpty &&
        _normKey(_pendingFragment) == key;
  }

  void _finalize(String sentence, {bool force = false}) {
    var s = sentence.trim();
    if (s.isEmpty || _isDuplicate(s)) return;

    // Count words; a fragment that is too short to translate meaningfully is
    // held and prepended to the next sentence instead of being translated alone.
    final words = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (!force && words < _minWords) {
      _pendingFragment = _pendingFragment.isEmpty ? s : '$_pendingFragment $s';
      _pendingAt = DateTime.now();
      return;
    }
    if (_pendingFragment.isNotEmpty) {
      s = '$_pendingFragment $s';
      _pendingFragment = '';
      _pendingAt = null;
    }

    // Guard again after merging a held fragment: the combined sentence may
    // itself repeat a recently finalized line.
    if (_isDuplicate(s, checkPending: false)) return;

    final entry = _CaptionEntry(s, DateTime.now());
    _entries.add(entry);
    _renderWall();
    _translateEntry(entry);
  }

  // Translate each finalized sentence as soon as it arrives — in parallel,
  // not in a serial queue. The previous version held one global lock and
  // waited for each HTTP round-trip (1-6s) before starting the next, so dense
  // dialogue piled up and translation lagged far behind the original caption.
  // Identical lines are served from a cache to avoid needless requests.
  void _translateEntry(_CaptionEntry entry) {
    final key = entry.original.trim().toLowerCase();
    final cached = _translationCache[key];
    if (cached != null) {
      entry.translated = cached;
      onCaption(entry.original, cached, true);
      _renderWall();
      return;
    }

    // Failed translations are never cached: once credentials are fixed, the
    // same line can be translated immediately instead of staying stuck as
    // original text for the rest of the session.
    _translator.translateStrict(entry.original).then((translated) {
      entry.translated = translated;
      if (_translationCache.length > 200) _translationCache.clear();
      _translationCache[key] = translated;
      onCaption(entry.original, translated, true);
      _renderWall();
    }).catchError((e) {
      _log('翻译失败: $e');
      entry.translated = entry.original;
      onCaption(entry.original, entry.original, true);
      _renderWall();
    });
  }

  void _prune() {
    final now = DateTime.now();
    // If a held fragment never got a following sentence (e.g. the speaker
    // stopped), flush it on its own so it is not lost forever.
    if (_pendingFragment.isNotEmpty &&
        _pendingAt != null &&
        now.difference(_pendingAt!).inMilliseconds > 1200) {
      final trailing = _pendingFragment;
      _pendingFragment = '';
      _pendingAt = null;
      _finalize(trailing, force: true);
    }
    final cutoff = now.subtract(_keepWindow);
    final before = _entries.length;
    _entries.removeWhere((e) => e.at.isBefore(cutoff));
    if (_entries.length != before) _renderWall();
  }

  /// Build the rolling subtitle wall text.
  ///
  /// - Original casing is kept exactly as recognized (no uppercasing).
  /// - Sentences close in time are grouped into one paragraph (dense speech),
  ///   but each sentence gets terminal punctuation so boundaries stay clear.
  /// - A longer pause starts a new paragraph (blank line).
  /// - Each paragraph shows the Chinese translation line above the original.
  void _renderWall({String? partial}) {
    // Group sentences into paragraphs: a gap larger than _denseGap starts a
    // new paragraph. Within a paragraph sentences keep their original casing
    // and are separated by punctuation, not glued into one untagged string.
    final paragraphs = List<List<_CaptionEntry>>.empty(growable: true);
    for (final e in _entries) {
      if (paragraphs.isEmpty ||
          e.at.difference(paragraphs.last.last.at) > _denseGap) {
        paragraphs.add([e]);
      } else {
        paragraphs.last.add(e);
      }
    }

    final buffer = StringBuffer();
    for (var p = 0; p < paragraphs.length; p++) {
      if (p > 0) buffer.writeln();
      final group = paragraphs[p];

      final zh = group
          .map((e) => _withEndMark(e.translated, '。'))
          .where((t) => t.isNotEmpty)
          .join('  ');
      if (zh.isNotEmpty) buffer.writeln(zh);

      final en = group
          .map((e) => _withEndMark(e.original.toLowerCase(), '.'))
          .where((t) => t.isNotEmpty)
          .join('  ');
      buffer.write(en);
    }

    if (partial != null && partial.isNotEmpty) {
      if (buffer.isNotEmpty) buffer.writeln();
      // The in-progress sentence has no terminal mark yet.
      buffer.write(partial.toLowerCase());
    }

    final text = buffer.toString().trim();
    _updateOverlay(text.isEmpty ? '等待识别…' : text);
  }

  /// Append a sentence-ending mark if [text] does not already end with one,
  /// so adjacent subtitles do not run together into a single unreadable line.
  String _withEndMark(String text, String mark) {
    final t = text.trim();
    if (t.isEmpty) return '';
    const marks = '.!?。！？…';
    if (marks.contains(t.substring(t.length - 1))) return t;
    return t + mark;
  }

  Future<void> _updateOverlay(String text) {
    return _control.invokeMethod('updateSubtitle', {'text': text});
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    await _audioSub?.cancel();
    _audioSub = null;
    _onlineAsr?.finish();
    _onlineAsr?.dispose();
    _onlineAsr = null;
    _usingOnline = false;
    await _control.invokeMethod('stopCapture');
    await _updateOverlay('已停止');
    onStateChanged(false);
  }

  void dispose() {
    _pruneTimer?.cancel();
    _audioSub?.cancel();
    _onlineAsr?.dispose();
    _asr.dispose();
    _translator.dispose();
  }
}
