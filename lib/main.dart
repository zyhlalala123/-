import 'dart:async';

import 'package:flutter/material.dart';

import 'services/caption_pipeline.dart';
import 'services/settings.dart';
import 'services/updater.dart';

/// One provider entry in the free-quota announcement.
class _NoticeEntry {
  final String name;
  final String quota;
  final String detail;
  final List<({String label, String url})> links;
  const _NoticeEntry({
    required this.name,
    required this.quota,
    required this.detail,
    required this.links,
  });
}

const List<_NoticeEntry> _notices = [
  _NoticeEntry(
    name: '百度智能云 · 实时语音识别',
    quota: '个人认证：3 并发 / 10 小时；企业认证：5 并发 / 10 小时',
    detail: '实时语音识别大模型与英文版均有 10 小时免费时长，免费额度在首次登录语音技术控制台时发放，永久有效。',
    links: [
      (label: '申请 API Key（控制台）', url: 'https://console.bce.baidu.com/ai/#/ai/speech/overview/index'),
      (label: '免费额度说明', url: 'https://cloud.baidu.com/doc/SPEECH/s/Wl9mh4doe'),
    ],
  ),
  _NoticeEntry(
    name: '阿里云 · 智能语音交互 ISI',
    quota: '新用户免费试用 3 个月：实时语音识别 2 路并发',
    detail: '试用期内实时语音识别/一句话识别各 2 路并发，录音文件识别每 24 小时可免费识别 2 小时音频。注意：升级为商用后无法切回试用版。',
    links: [
      (label: '开通服务 / 创建项目拿 Appkey', url: 'https://nls-portal.console.aliyun.com/applist'),
      (label: '创建 AccessKey（RAM）', url: 'https://ram.console.aliyun.com/'),
      (label: '免费试用说明', url: 'https://help.aliyun.com/zh/document_detail/423435.html'),
    ],
  ),
  _NoticeEntry(
    name: '腾讯云 · 语音识别 ASR V2',
    quota: '实时语音识别：每月 5 小时（免费额度长期有效）',
    detail: '开通服务后每月自动发放免费资源包：实时语音识别 5 小时、一句话识别 5000 次、录音文件识别 10 小时。新用户默认关闭后付费，不会产生欠费。',
    links: [
      (label: '申请密钥 AppID/SecretId/Key', url: 'https://console.cloud.tencent.com/cam/capi'),
      (label: '开通语音识别服务', url: 'https://console.cloud.tencent.com/asr'),
      (label: '免费额度说明', url: 'https://cloud.tencent.com/document/product/1093/35686'),
    ],
  ),
  _NoticeEntry(
    name: '讯飞开放平台 · 实时语音转写',
    quota: '个人认证：每月 10000 分钟免费转写时长',
    detail: '需在产品页先领取免费使用权限，再创建应用获取 AppID 与 APIKey。免费额度以控制台实时显示为准，超出后需购买时长。',
    links: [
      (label: '控制台（创建应用拿密钥）', url: 'https://console.xfyun.cn'),
      (label: '实时语音转写文档', url: 'https://xfyun.cn/doc/asr/rtasr/API.html'),
    ],
  ),
];

/// Cinema-dark design tokens. Gold = marquee, teal = live, coral = warning.
class _C {
  static const bg = Color(0xFF0B0B14);
  static const surface = Color(0xFF161624);
  static const surfaceHigh = Color(0xFF1F1F33);
  static const surfaceField = Color(0xFF12121F);
  static const gold = Color(0xFFE8B44C);
  static const goldSoft = Color(0x33E8B44C);
  static const teal = Color(0xFF3ECFCF);
  static const coral = Color(0xFFFF6584);
  static const green = Color(0xFF4ADE80);
  static const text = Color(0xFFF2F0EA);
  static const textSub = Color(0xFF9A9AAE);
  static const line = Color(0xFF2E2E44);
  static const radius = BorderRadius.all(Radius.circular(16));
  static const smallRadius = BorderRadius.all(Radius.circular(10));

  static BoxDecoration card({bool elevated = false}) => BoxDecoration(
        color: elevated ? surfaceHigh : surface,
        borderRadius: radius,
        border: Border.all(color: line),
      );
}

void main() => runApp(const SubtitleApp());

class SubtitleApp extends StatelessWidget {
  const SubtitleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '实时字幕翻译',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: _C.gold, brightness: Brightness.dark),
        scaffoldBackgroundColor: _C.bg,
        cardColor: _C.surface,
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: _C.surfaceField,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: _C.smallRadius,
            borderSide: const BorderSide(color: _C.line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: _C.smallRadius,
            borderSide: const BorderSide(color: _C.line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: _C.smallRadius,
            borderSide: const BorderSide(color: _C.gold, width: 1.5),
          ),
          labelStyle: const TextStyle(color: _C.textSub, fontSize: 13),
          hintStyle: const TextStyle(color: _C.textSub, fontSize: 12),
        ),
      ),
      // Lock the main UI to standard text scale so system font enlargement
      // cannot blow up fixed-width rows. Overlay subtitle size is independent.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.0)),
        child: child ?? const SizedBox.shrink(),
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final CaptionPipeline _pipeline;
  bool _running = false;
  bool _overlayGranted = false;
  String _source = '';
  String _translated = '';
  String _message = '准备就绪';
  String _selfTest = '未测试';
  Timer? _diagTimer;

  // Diagnostics update on a timer but must NOT rebuild the whole page (that
  // used to reset every TextField mid-typing). Only the diagnostics card listens.
  final ValueNotifier<String> _diagText = ValueNotifier<String>('');

  late TranslateSettings _ts;
  String _testResult = '';
  bool _testing = false;

  late SubtitleStyle _style;

  late AsrSettings _asr;
  String _asrTestResult = '';
  bool _asrTesting = false;

  // Self-update state.
  late final Updater _updater;
  late UpdateSettings _updateSettings;
  String _appVersion = '...';
  String _updateStatus = '';
  ReleaseInfo? _release;
  bool _checkingUpdate = false;
  bool _downloading = false;
  double _downloadProgress = 0;

  // Persistent controllers — created once, never rebuilt. This fixes the old
  // bug where a 500ms setState recreated controllers and reset the cursor /
  // dropped characters while typing an API key.
  final _urlCtrl = TextEditingController();
  final _resultPathCtrl = TextEditingController();
  final _transKeyCtrl = TextEditingController();
  final _transAppIdCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _regionCtrl = TextEditingController();
  final _testCtrl = TextEditingController(text: 'Hello world, this is a test.');
  final _asrAppIdCtrl = TextEditingController();
  final _asrProjectUrlCtrl = TextEditingController();
  final _asrKeyCtrl = TextEditingController();
  final _asrSecretCtrl = TextEditingController();
  final _asrTokenCtrl = TextEditingController();
  final _asrModelCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _ts = TranslateSettings();
    _style = SubtitleStyle();
    _asr = AsrSettings();
    _updateSettings = UpdateSettings();
    _updater = Updater();
    _pipeline = CaptionPipeline(
      onCaption: (source, translated, endpoint) {
        if (!mounted) return;
        setState(() {
          _source = source;
          _translated = translated;
        });
      },
      onError: (error) {
        if (!mounted) return;
        setState(() => _message = error);
      },
      onStateChanged: (running) {
        if (!mounted) return;
        setState(() {
          _running = running;
          _message = running ? '正在采集浏览器音频…' : '已停止';
          if (!running) {
            _source = '';
            _translated = '';
          }
        });
      },
      translateSettings: _ts,
    );
    _syncControllers();
    _loadSettings();
    _checkOverlayPermission();
    _diagTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      _diagText.value = _pipeline.diagnostics;
    });
  }

  /// Push settings values into the persistent controllers. Called after loading
  /// from disk and after applying a preset / switching provider.
  void _syncControllers() {
    _urlCtrl.text = _ts.urlTemplate;
    _resultPathCtrl.text = _ts.resultPath;
    _transKeyCtrl.text = _ts.apiKey;
    _transAppIdCtrl.text = _ts.appId;
    _emailCtrl.text = _ts.email;
    _regionCtrl.text = _ts.region;
    _asrAppIdCtrl.text =
        _asr.provider == 'aliyun' ? _asr.appKeyFor(_asr.language) : _asr.appId;
    _asrProjectUrlCtrl.text =
        _asr.provider == 'aliyun' ? _asr.projectUrlFor(_asr.language) : '';
    _asrKeyCtrl.text = _asr.apiKey;
    _asrSecretCtrl.text = _asr.secretKey;
    _asrTokenCtrl.text = _asr.accessToken;
    _asrModelCtrl.text = _asr.model;
  }

  Future<void> _loadSettings() async {
    await AppSettings.init();
    final ts = AppSettings.loadTranslate();
    final st = AppSettings.loadStyle();
    final asr = AppSettings.loadAsr();
    final upd = AppSettings.loadUpdate();
    _pipeline.applyTranslateSettings(ts);
    _pipeline.applyAsrSettings(asr);
    await _pipeline.applyStyle(st);
    final ver = await _updater.appVersion();
    if (!mounted) return;
    setState(() {
      _ts = ts;
      _style = st;
      _asr = asr;
      _updateSettings = upd;
      _appVersion = ver['versionName']?.toString().isNotEmpty == true
          ? 'v${ver['versionName']} (${ver['versionCode']})'
          : '未知';
    });
    _syncControllers();
  }

  // ---- translation settings actions ----

  void _updateTranslate(TranslateSettings Function() mutator) {
    setState(() => _ts = mutator());
    _pipeline.applyTranslateSettings(_ts);
    AppSettings.saveTranslate(_ts);
  }

  Future<void> _applyPreset(TranslateSettings? preset) async {
    if (preset == null) return;
    final copy = TranslateSettings(
      name: preset.name,
      provider: preset.provider,
      region: preset.region,
      appId: preset.appId,
      urlTemplate: preset.urlTemplate,
      resultPath: preset.resultPath,
      apiKey: preset.apiKey,
      email: _ts.email, // keep the user's quota email across presets
      from: preset.from,
      to: preset.to,
      method: preset.method,
    );
    _updateTranslate(() => copy);
    _syncControllers();
    if (!mounted) return;
    setState(() => _testResult = '');
  }

  Future<void> _runTranslateTest() async {
    setState(() {
      _testing = true;
      _testResult = '调用中…';
    });
    final result = await _pipeline.testTranslate(_testCtrl.text);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = result;
    });
  }

  // ---- subtitle style actions ----

  void _updateStyle(SubtitleStyle Function() mutator) {
    setState(() => _style = mutator());
    _pipeline.applyStyle(_style);
    AppSettings.saveStyle(_style);
  }

  // ---- online ASR actions ----

  void _updateAsr(AsrSettings Function() mutator) {
    setState(() => _asr = mutator());
    _pipeline.applyAsrSettings(_asr);
    AppSettings.saveAsr(_asr);
  }

  /// Switching the Alibaba recognition language switches the *project* being
  /// configured: Appkey and project URL inputs follow the selected language.
  void _selectAliyunLanguage(String code) {
    final c = code.trim().toLowerCase();
    if (c.isEmpty || c == _asr.language.toLowerCase()) return;
    _updateAsr(() => _asr.copyWith(language: c));
    _syncControllers();
  }

  Future<void> _runAsrTest() async {
    setState(() {
      _asrTesting = true;
      _asrTestResult = '连接中…';
    });
    _pipeline.applyAsrSettings(_asr);
    final msg = await _pipeline.testOnlineAsr();
    if (!mounted) return;
    setState(() {
      _asrTesting = false;
      _asrTestResult = msg;
    });
  }

  // ---- self-update actions ----

  Future<void> _checkUpdate() async {
    // Update source is fixed to the project's own public repo; nothing to edit.
    setState(() {
      _checkingUpdate = true;
      _updateStatus = '检查中…';
      _release = null;
    });
    final rel = await _updater.checkLatest(_updateSettings);
    if (!mounted) return;
    if (rel == null) {
      setState(() {
        _checkingUpdate = false;
        _updateStatus = '未找到 Release，或网络/仓库地址有误';
      });
      return;
    }
    final local = (await _updater.appVersion())['versionName']?.toString() ?? '';
    final newer = _updater.isNewer(rel.version, local);
    setState(() {
      _checkingUpdate = false;
      _release = rel;
      _updateStatus = newer
          ? '发现新版本 ${rel.version}（当前 v$local）'
          : '已是最新版本 ${rel.version}';
    });
  }

  Future<void> _downloadAndInstall() async {
    final rel = _release;
    if (rel == null) return;
    if (!mounted) return;

    // Android 8+ needs the user to allow installing from this app.
    if (!await _updater.canInstallUnknown()) {
      setState(() => _updateStatus = '请先允许「安装未知应用」权限，再点下载');
      await _updater.requestInstallPermission();
      return;
    }

    setState(() {
      _downloading = true;
      _downloadProgress = 0;
      _updateStatus = '下载中…';
    });
    try {
      final path = await _updater.downloadApk(
        rel,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = total > 0 ? received / total : 0;
          });
        },
        onStatus: (status) {
          if (!mounted) return;
          setState(() => _updateStatus = status);
        },
      );
      if (!mounted) return;
      setState(() => _updateStatus = '下载完成，正在调起安装…');
      final ok = await _updater.install(path);
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _updateStatus = ok ? '已调起安装器，请按提示完成' : '调起安装失败，请检查权限';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _updateStatus = '下载失败：$e';
      });
    }
  }

  // ---- core actions ----

  Future<void> _runSelfTest() async {
    setState(() => _selfTest = '测试中…');
    final result = await _pipeline.selfTest();
    if (!mounted) return;
    setState(() => _selfTest = result);
  }

  Future<void> _checkOverlayPermission() async {
    final granted = await _pipeline.hasOverlayPermission();
    if (!mounted) return;
    setState(() => _overlayGranted = granted);
  }

  Future<void> _requestOverlay() async {
    await _pipeline.requestOverlayPermission();
  }

  Future<void> _toggle() async {
    if (_running) {
      await _pipeline.stop();
      return;
    }
    if (!_overlayGranted) {
      await _requestOverlay();
      setState(() => _message = '请先授予「显示在其他应用上层」权限，再返回点开始');
      return;
    }
    setState(() => _message = '正在初始化识别模型…');
    await _pipeline.start();
  }

  @override
  void dispose() {
    _diagTimer?.cancel();
    _diagText.dispose();
    _urlCtrl.dispose();
    _resultPathCtrl.dispose();
    _transKeyCtrl.dispose();
    _transAppIdCtrl.dispose();
    _emailCtrl.dispose();
    _regionCtrl.dispose();
    _testCtrl.dispose();
    _asrAppIdCtrl.dispose();
    _asrProjectUrlCtrl.dispose();
    _asrKeyCtrl.dispose();
    _asrSecretCtrl.dispose();
    _asrTokenCtrl.dispose();
    _asrModelCtrl.dispose();
    _updater.dispose();
    _pipeline.dispose();
    super.dispose();
  }

  // =========================================================================
  // UI
  // =========================================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: _C.bg,
        elevation: 0,
        titleSpacing: 20,
        leading: const Icon(Icons.subtitles_rounded, color: _C.gold, size: 26),
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('看剧实时字幕', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: _C.text)),
            Text('CINEMA SUBTITLE', style: TextStyle(fontSize: 9, letterSpacing: 2, color: _C.gold)),
          ],
        ),
        actions: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(right: 16),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: _running ? _C.goldSoft : _C.surfaceHigh,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _running ? _C.gold : _C.line),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.circle, size: 8, color: _running ? _C.gold : _C.textSub),
                  const SizedBox(width: 6),
                  Text(_running ? '运行中' : '未启动',
                      style: TextStyle(fontSize: 11, color: _running ? _C.gold : _C.textSub)),
                ],
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _buildHero(),
          const SizedBox(height: 16),
          _buildIntroCard(),
          const SizedBox(height: 12),
          _buildNoticeCard(),
          const SizedBox(height: 12),
          _buildAsrCard(),
          const SizedBox(height: 12),
          _buildTranslateCard(),
          const SizedBox(height: 12),
          _buildStyleCard(),
          const SizedBox(height: 12),
          _buildUpdateCard(),
          const SizedBox(height: 12),
          _buildDiagnosticsCard(),
          const SizedBox(height: 12),
          _buildPreview(),
        ],
      ),
    );
  }

  Widget _buildHero() {
    return Container(
      decoration: BoxDecoration(
        borderRadius: _C.radius,
        gradient: LinearGradient(
          colors: [const Color(0xFF1A1A2E), const Color(0xFF12121F)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: _C.line),
      ),
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      child: Column(
        children: [
          Text(
            _running ? '字幕正在悬浮显示' : '让每一句台词都看得见',
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: _C.text),
          ),
          const SizedBox(height: 6),
          Text(_message, style: const TextStyle(fontSize: 12, color: _C.textSub), textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text('识别引擎 · ${_pipeline.asrStatus}', style: const TextStyle(fontSize: 11, color: _C.teal)),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              onPressed: _toggle,
              icon: Icon(_running ? Icons.stop_rounded : Icons.play_arrow_rounded, size: 26),
              label: Text(_running ? '停止字幕' : '开始字幕',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              style: FilledButton.styleFrom(
                backgroundColor: _running ? _C.coral : _C.gold,
                foregroundColor: _C.bg,
                shape: RoundedRectangleBorder(borderRadius: _C.smallRadius),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCard({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required Widget child,
    bool expanded = false,
  }) {
    return Container(
      decoration: _C.card(),
      child: ExpansionTile(
        initiallyExpanded: expanded,
        leading: Icon(icon, color: color, size: 22),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, color: _C.text, fontSize: 15)),
        subtitle: Text(subtitle, style: const TextStyle(color: _C.textSub, fontSize: 11)),
        iconColor: _C.gold,
        collapsedIconColor: _C.textSub,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [child],
      ),
    );
  }

  Widget _buildIntroCard() {
    return _buildSectionCard(
      icon: Icons.info_outline_rounded,
      color: _C.teal,
      title: '使用说明',
      subtitle: '3 步开始看剧',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '1. 授予悬浮窗权限（显示在其他应用上层）\n'
            '2. 点「开始」，在弹窗中允许「录制屏幕/音频」\n'
            '3. 切到浏览器播放视频，字幕会悬浮显示',
            style: TextStyle(height: 1.7, fontSize: 13, color: _C.text),
          ),
          const SizedBox(height: 6),
          const Text('支持 Chrome / Firefox 普通网页视频；DRM 平台（Netflix/爱奇艺等）抓不到声音。',
              style: TextStyle(fontSize: 11, color: _C.textSub)),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(
                _overlayGranted ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
                color: _overlayGranted ? _C.green : _C.coral,
                size: 18,
              ),
              const SizedBox(width: 6),
              Text(_overlayGranted ? '悬浮窗权限：已授予' : '悬浮窗权限：未授予',
                  style: const TextStyle(fontSize: 12, color: _C.text)),
              if (!_overlayGranted) ...[
                const Spacer(),
                TextButton(onPressed: _requestOverlay, child: const Text('去授权', style: TextStyle(color: _C.gold))),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openLink(String url) async {
    final ok = await _pipeline.openUrl(url);
    if (!ok && mounted) {
      setState(() => _message = '无法打开浏览器，请长按网址复制后用浏览器访问');
    }
  }

  Widget _noticeLink(String label, String url) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: InkWell(
        onTap: () => _openLink(url),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.link_rounded, size: 13, color: _C.gold),
            const SizedBox(width: 5),
            Expanded(
              child: Text(label,
                  style: const TextStyle(fontSize: 11, color: _C.gold, decoration: TextDecoration.underline)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoticeCard() {
    return _buildSectionCard(
      icon: Icons.campaign_rounded,
      color: _C.gold,
      title: '公告 · 各家免费额度',
      subtitle: '点网址直接打开 · 额度以官方实时显示为准',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '在线识别需用自己的密钥（免费额度通常够看剧）。选一家申请后填到下方「语音识别设置」。不填则走本地英文模型（离线可用）。',
            style: TextStyle(fontSize: 12, color: _C.text, height: 1.5),
          ),
          const SizedBox(height: 8),
          const Text(
            '翻译默认用 MyMemory 免费额度：匿名 5000 字符/天；填有效邮箱可达 50000 字符/天。',
            style: TextStyle(fontSize: 11, color: _C.textSub, height: 1.5),
          ),
          const SizedBox(height: 12),
          ..._notices.map((n) => Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _C.surfaceField,
                  borderRadius: _C.smallRadius,
                  border: Border.all(color: _C.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(n.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _C.text)),
                    const SizedBox(height: 4),
                    Text(n.quota, style: const TextStyle(fontSize: 12, color: _C.gold, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(n.detail, style: const TextStyle(fontSize: 11, color: _C.textSub, height: 1.5)),
                    const SizedBox(height: 6),
                    ...n.links.map((l) => _noticeLink(l.label, l.url)),
                  ],
                ),
              )),
          const Text('提示：额度与政策会调整，具体以各家官网/控制台为准。',
              style: TextStyle(fontSize: 10, color: _C.textSub)),
        ],
      ),
    );
  }

  /// Languages offered as quick project tabs under Alibaba ASR settings.
  List<String> _aliyunProjectCodes() {
    final codes = <String>['en', 'ja', 'ko', 'zh-cn'];
    for (final k in _asr.appKeys.keys) {
      if (!codes.contains(k)) codes.add(k);
    }
    final cur = _asr.language.trim().toLowerCase();
    if (cur.isNotEmpty && !codes.contains(cur)) codes.add(cur);
    return codes;
  }

  /// Project setup guide that follows the currently selected ASR language.
  /// Alibaba NLS binds the model to a project/Appkey, so each language has its
  /// own project name, model and sample sentence.
  Widget _buildAliyunProjectCard() {
    final code = _asr.language.trim().toLowerCase();
    final guide = AsrSettings.aliyunGuideFor(code);
    final curKey = _asr.appKeyFor(code);
    final curUrl = _asr.projectUrlFor(code);
    const consoleUrl = 'https://nls-portal.console.aliyun.com/applist';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: _C.surfaceField, borderRadius: _C.smallRadius),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${guide.label}项目（$code）· ${guide.model}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _C.teal)),
          const SizedBox(height: 6),
          Text('① 点下方「打开阿里云项目列表」，新建项目并命名 ${guide.projectName}（已有对应项目可跳过）。',
              style: const TextStyle(fontSize: 11, color: _C.textSub, height: 1.45)),
          Text('② 项目功能配置 → 语音识别 ASR「修改配置」→ 选【${guide.model}】→ 用右侧测试区念「${guide.sample}」→ 确认使用。',
              style: const TextStyle(fontSize: 11, color: _C.textSub, height: 1.45)),
          Text('③ 复制这个项目的 Appkey 填到下方；AccessKey 一套通用，不用重建。',
              style: const TextStyle(fontSize: 11, color: _C.textSub, height: 1.45)),
          const SizedBox(height: 6),
          Text('注意：英文项目的 Appkey 不能用于${guide.label}识别，必须为每种语言单独建项目。',
              style: const TextStyle(fontSize: 11, color: _C.gold, height: 1.4)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => _openLink(consoleUrl),
                icon: const Icon(Icons.open_in_browser_rounded, size: 14),
                label: const Text('打开阿里云项目列表', style: TextStyle(fontSize: 11)),
              ),
              if (curUrl.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => _openLink(curUrl),
                  icon: const Icon(Icons.link_rounded, size: 14),
                  label: Text('打开${guide.label}项目页', style: const TextStyle(fontSize: 11)),
                ),
            ],
          ),
          if (curKey.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('当前 ${guide.label}项目 Appkey：${curKey.length > 8 ? "${curKey.substring(0, 8)}…" : curKey}',
                style: const TextStyle(fontSize: 10, color: _C.teal)),
          ],
        ],
      ),
    );
  }

  Widget _buildAsrCard() {
    final providerLabel = {
      'baidu': '百度智能云', 'aliyun': '阿里云 ISI', 'tencent': '腾讯云 ASR V2', 'xfyun': '讯飞 rtasr',
    }[_asr.provider] ?? '百度智能云';
    final modeLabel = {
      'auto': '自动（在线优先，失败转本地）', 'online': '仅在线', 'local': '仅本地英文',
    }[_asr.mode] ?? '自动';

    const providerInfo = <String, Map<String, String>>{
      'baidu': {
        'title': '百度智能云 · 实时语音识别',
        'console': 'console.bce.baidu.com/ai/#/ai/speech/overview/index',
        'doc': 'ai.baidu.com/ai-doc/SPEECH/rmwdj6ina',
        'steps': '注册账号 → 语音技术 → 创建应用 → 复制 API Key 填入下方。实时语音有免费试用额度。',
      },
      'aliyun': {
        'title': '阿里云 · 智能语音交互 ISI（语音转写）',
        'console': 'nls-portal.console.aliyun.com/applist',
        'doc': 'help.aliyun.com/zh/isi/user-guide/websocket',
        'steps': '识别语言由【项目绑定的模型】决定，不支持接口动态切换。下面先选语言，再按该语言的项目配置页建项目、选对应模型并复制 Appkey；一种语言一个项目，AccessKey 一套通用。',
      },
      'tencent': {
        'title': '腾讯云 · 语音识别 ASR V2（WebSocket）',
        'console': 'console.cloud.tencent.com/cam/capi',
        'doc': 'cloud.tencent.com/document/product/1093/131127',
        'steps': '开通语音识别服务 → API 密钥管理页创建密钥 → 填入 AppID / SecretId / SecretKey。引擎模型默认 16k_zh_en_2.0。',
      },
      'xfyun': {
        'title': '讯飞开放平台 · 实时语音转写（标准版）',
        'console': 'console.xfyun.cn',
        'doc': 'xfyun.cn/doc/asr/rtasr/API.html',
        'steps': '创建应用 → 添加「实时语音转写」服务 → 复制 AppID 和 APIKey 填入下方。识别语言填 cn（中英混合）或 en（英文）。',
      },
    };
    final info = providerInfo[_asr.provider] ?? providerInfo['baidu']!;

    return _buildSectionCard(
      icon: Icons.record_voice_over_rounded,
      color: _C.teal,
      title: '语音识别设置',
      subtitle: '$providerLabel · $modeLabel',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _FieldLabel('在线识别服务商'),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            initialValue: _asr.provider,
            isDense: true,
            isExpanded: true,
            items: const [
              DropdownMenuItem(value: 'baidu', child: Text('百度智能云（qianfan-asr-v1）')),
              DropdownMenuItem(value: 'aliyun', child: Text('阿里云 ISI（英文/多语种模型）')),
              DropdownMenuItem(value: 'tencent', child: Text('腾讯云 ASR V2（大模型 2.0）')),
              DropdownMenuItem(value: 'xfyun', child: Text('讯飞实时语音转写（标准版）')),
            ],
            onChanged: (v) {
              final p = v ?? 'baidu';
              _updateAsr(() => _asr.copyWith(
                    provider: p,
                    model: AsrSettings.defaultModel(p),
                    language: p == 'xfyun' ? 'cn' : _asr.language,
                  ));
              _syncControllers();
            },
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: _C.surfaceField, borderRadius: _C.smallRadius),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(info['title']!, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _C.text)),
                const SizedBox(height: 6),
                SelectableText('控制台: ${info['console']}', style: const TextStyle(fontSize: 11, color: _C.teal)),
                SelectableText('文档: ${info['doc']}', style: const TextStyle(fontSize: 11, color: _C.teal)),
                const SizedBox(height: 4),
                const Text('（长按网址可复制）', style: TextStyle(fontSize: 10, color: _C.textSub)),
                Text(info['steps']!, style: const TextStyle(fontSize: 11, color: _C.textSub, height: 1.5)),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const _FieldLabel('识别模式'),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            initialValue: _asr.mode,
            isDense: true,
            isExpanded: true,
            items: const [
              DropdownMenuItem(value: 'auto', child: Text('自动（在线优先，失败转本地英文）')),
              DropdownMenuItem(value: 'online', child: Text('仅在线（失败即停止）')),
              DropdownMenuItem(value: 'local', child: Text('仅本地英文（离线可用）')),
            ],
            onChanged: (v) => _updateAsr(() => _asr.copyWith(mode: v ?? 'auto')),
          ),
          const SizedBox(height: 10),
          const Text('在线需填对应服务商密钥；留空或连接失败时按上面的模式回退到本地英文模型。',
              style: TextStyle(fontSize: 11, color: _C.textSub)),
          const SizedBox(height: 12),

          if (_asr.provider == 'aliyun') ...[
            const _FieldLabel('识别语言（对应一个阿里云项目）'),
            const SizedBox(height: 6),
            _buildLanguageDropdown(
              label: '选择要配置的语言项目',
              value: _asr.language,
              onChanged: _selectAliyunLanguage,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final code in _aliyunProjectCodes())
                  ChoiceChip(
                    label: Text('${AsrSettings.aliyunGuideFor(code).label}'
                        '${_asr.appKeyFor(code).isNotEmpty ? ' ✓' : ''}'),
                    selected: _asr.language.toLowerCase() == code,
                    showCheckmark: false,
                    backgroundColor: _C.surfaceField,
                    selectedColor: _C.teal.withValues(alpha: 0.25),
                    labelStyle: TextStyle(
                      fontSize: 11,
                      color: _asr.language.toLowerCase() == code ? _C.teal : _C.textSub,
                    ),
                    side: BorderSide.none,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => _selectAliyunLanguage(code),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _buildAliyunProjectCard(),
            const SizedBox(height: 10),
            TextField(
              controller: _asrProjectUrlCtrl,
              onChanged: (v) => _updateAsr(() => _asr.withProjectUrl(_asr.language, v)),
              decoration: const InputDecoration(
                labelText: '此项目的阿里云详情页网址（可选）',
                hintText: '从浏览器地址栏复制，保存后可一键直达该项目',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _asrAppIdCtrl,
              onChanged: (v) => _updateAsr(() => _asr.withAppKey(_asr.language, v)),
              decoration: InputDecoration(
                labelText: 'Appkey（${AsrSettings.aliyunGuideFor(_asr.language).label} ${_asr.language} 项目）',
                hintText: '粘贴 ${AsrSettings.aliyunGuideFor(_asr.language).projectName} 项目的 Appkey',
              ),
            ),
            if (_asr.appKeys.isNotEmpty) ...[
              const SizedBox(height: 10),
              const _FieldLabel('已配置的多语言项目（点击切换）'),
              const SizedBox(height: 4),
              ..._asr.appKeys.keys.toList().map((code) {
                final g = AsrSettings.aliyunGuideFor(code);
                final key = _asr.appKeyFor(code);
                return Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _selectAliyunLanguage(code),
                        child: Text(
                          '${g.label}（$code）：${key.length > 8 ? "${key.substring(0, 8)}…" : key}',
                          style: TextStyle(
                            fontSize: 11,
                            color: _asr.language.toLowerCase() == code ? _C.teal : _C.text,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      icon: const Icon(Icons.close_rounded, size: 14, color: _C.textSub),
                      onPressed: () {
                        _updateAsr(() => _asr.withAppKey(code, ''));
                        _syncControllers();
                      },
                    ),
                  ],
                );
              }),
              const SizedBox(height: 4),
              const Text('切换项目后需重新点「开始抓声」生效。',
                  style: TextStyle(fontSize: 10, color: _C.gold)),
            ],
            const SizedBox(height: 10),
          ] else ...[
            if (_asr.provider != 'baidu') ...[
              TextField(
                controller: _asrAppIdCtrl,
                onChanged: (v) => _updateAsr(() => _asr.copyWith(appId: v)),
                decoration: InputDecoration(
                  labelText: 'AppID（${_asr.provider == 'tencent' ? '腾讯云' : '讯飞'}）',
                ),
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                if (_asr.provider == 'baidu' || _asr.provider == 'tencent')
                  Expanded(
                    child: TextField(
                      controller: _asrModelCtrl,
                      onChanged: (v) => _updateAsr(() => _asr.copyWith(model: v)),
                      decoration: const InputDecoration(labelText: '模型'),
                    ),
                  ),
                if (_asr.provider == 'baidu' || _asr.provider == 'tencent') const SizedBox(width: 8),
                Expanded(child: _buildLanguageDropdown(
                  label: '识别语言',
                  value: _asr.language,
                  onChanged: (v) => _updateAsr(() => _asr.copyWith(language: v)),
                )),
              ],
            ),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _asrKeyCtrl,
            onChanged: (v) => _updateAsr(() => _asr.copyWith(apiKey: v)),
            decoration: InputDecoration(labelText: _asr.apiKeyLabel),
            obscureText: true,
          ),
          const SizedBox(height: 10),
          if (_asr.provider == 'aliyun' || _asr.provider == 'tencent') ...[
            TextField(
              controller: _asrSecretCtrl,
              onChanged: (v) => _updateAsr(() => _asr.copyWith(secretKey: v)),
              decoration: InputDecoration(labelText: _asr.provider == 'aliyun'
                  ? 'AccessKey Secret（阿里云）' : 'SecretKey（腾讯云）'),
              obscureText: true,
            ),
            const SizedBox(height: 10),
          ],
          if (_asr.provider == 'baidu') ...[
            TextField(
              controller: _asrTokenCtrl,
              onChanged: (v) => _updateAsr(() => _asr.copyWith(accessToken: v)),
              decoration: const InputDecoration(labelText: 'Access Token（可选，填了就替代 API Key）'),
              obscureText: true,
            ),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonal(
              onPressed: _asrTesting ? null : _runAsrTest,
              style: FilledButton.styleFrom(
                backgroundColor: _C.surfaceHigh,
                foregroundColor: _C.gold,
                shape: RoundedRectangleBorder(borderRadius: _C.smallRadius),
              ),
              child: Text(_asrTesting ? '连接中…' : '测试在线连接'),
            ),
          ),
          const SizedBox(height: 8),
          _resultBox(_asrTestResult.isEmpty ? '测试结果会显示在这里' : _asrTestResult),
        ],
      ),
    );
  }

  Widget _buildTranslateCard() {
    final isMs = _ts.provider == 'microsoft';
    final isBaidu = _ts.provider == 'baidu';
    final isGeneric = !isMs && !isBaidu;
    return _buildSectionCard(
      icon: Icons.translate_rounded,
      color: _C.gold,
      title: '翻译接口设置',
      subtitle: '当前：${_ts.name}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isMs)
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('微软 Translator F0：每月 200 万字符免费，日韩支持好。需 Azure 账号。',
                    style: TextStyle(fontSize: 11, color: _C.textSub)),
                SizedBox(height: 2),
                SelectableText('portal.azure.com → 创建「翻译器」资源 → 密钥和终结点',
                    style: TextStyle(fontSize: 10, color: _C.teal)),
              ],
            )
          else if (isBaidu)
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('百度通用翻译：个人实名认证后每月 100 万字符免费，无需信用卡。',
                    style: TextStyle(fontSize: 11, color: _C.textSub)),
                SizedBox(height: 2),
                SelectableText('fanyi-api.baidu.com → 开通通用翻译 API（高级版）→ 获取 APPID 与密钥',
                    style: TextStyle(fontSize: 10, color: _C.teal)),
              ],
            )
          else
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('默认 MyMemory 免费接口，无需密钥。想用自己的接口在下方填。',
                    style: TextStyle(fontSize: 11, color: _C.textSub)),
                SizedBox(height: 2),
                SelectableText('mymemory.translated.net/doc/usagelimits.php',
                    style: TextStyle(fontSize: 10, color: _C.teal)),
              ],
            ),
          const SizedBox(height: 12),
          const _FieldLabel('预设'),
          const SizedBox(height: 6),
          DropdownButtonFormField<TranslateSettings>(
            initialValue: null,
            isDense: true,
            isExpanded: true,
            hint: const Text('选择一个预设'),
            items: TranslateSettings.presets
                .map((p) => DropdownMenuItem(value: p, child: Text(p.name)))
                .toList(),
            onChanged: _applyPreset,
          ),
          const SizedBox(height: 12),
          if (isGeneric) ...[
            TextField(
              controller: _urlCtrl,
              onChanged: (v) => _updateTranslate(() => _ts.copyWith(urlTemplate: v)),
              decoration: const InputDecoration(
                labelText: 'API 地址模板',
                hintText: '{q} {from} {to} {key} {email} 为占位符',
              ),
              maxLines: 2,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _resultPathCtrl,
              onChanged: (v) => _updateTranslate(() => _ts.copyWith(resultPath: v)),
              decoration: const InputDecoration(
                labelText: '译文在 JSON 中的路径（留空=纯文本）',
                hintText: '如 responseData.translatedText 或 0.0.0',
              ),
            ),
            const SizedBox(height: 10),
          ] else if (isMs) ...[
            TextField(
              controller: _regionCtrl,
              onChanged: (v) => _updateTranslate(() => _ts.copyWith(region: v.trim())),
              decoration: const InputDecoration(
                labelText: 'Azure 区域（Region）',
                hintText: '如 eastasia / japaneast，见「密钥和终结点」页',
              ),
            ),
            const SizedBox(height: 10),
          ] else ...[
            TextField(
              controller: _transAppIdCtrl,
              keyboardType: TextInputType.number,
              onChanged: (v) => _updateTranslate(() => _ts.copyWith(appId: v.trim())),
              decoration: const InputDecoration(
                labelText: '百度 APPID（必填）',
                hintText: '百度翻译控制台「我的服务」处复制',
              ),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _transKeyCtrl,
                  onChanged: (v) => _updateTranslate(() => _ts.copyWith(apiKey: v)),
                  decoration: InputDecoration(
                    labelText: isMs
                        ? '订阅密钥（Azure，必填）'
                        : isBaidu
                            ? '百度密钥（Secret，必填）'
                            : 'API Key（可选）',
                  ),
                  obscureText: true,
                ),
              ),
              if (isGeneric) ...[
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: _ts.method,
                  dropdownColor: _C.surfaceHigh,
                  items: ['GET', 'POST']
                      .map((m) => DropdownMenuItem(value: m, child: Text(m, style: const TextStyle(color: _C.text))))
                      .toList(),
                  onChanged: (v) => _updateTranslate(() => _ts.copyWith(method: v ?? 'GET')),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: _buildLanguageDropdown(
                label: '源语言', value: _ts.from,
                onChanged: (v) => _updateTranslate(() => _ts.copyWith(from: v)),
              )),
              const SizedBox(width: 8),
              Expanded(child: _buildLanguageDropdown(
                label: '目标语言', value: _ts.to,
                onChanged: (v) => _updateTranslate(() => _ts.copyWith(to: v)),
              )),
            ],
          ),
          const SizedBox(height: 14),
          if (isGeneric) ...[
            // MyMemory email quota block.
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _C.surfaceField,
                borderRadius: _C.smallRadius,
                border: Border.all(color: _C.gold.withValues(alpha: 0.35)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: const [
                      Icon(Icons.bolt_rounded, size: 15, color: _C.gold),
                      SizedBox(width: 6),
                      Text('MyMemory 邮箱提额（可选）',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _C.gold)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    onChanged: (v) => _updateTranslate(() => _ts.copyWith(email: v.trim())),
                    decoration: const InputDecoration(
                      labelText: '提额邮箱（填在 de 参数里）',
                      hintText: 'you@example.com，留空则匿名 5000 字符/天',
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text('填有效邮箱可把额度从 5000 提到 50000 字符/天。但请注意弊端：',
                      style: TextStyle(fontSize: 11, color: _C.text, height: 1.5)),
                  const Text(
                    '① 邮箱不注册、不验证、不发信，只是 "de" 联系参数；\n'
                    '② 官方未承诺按邮箱各自独立计费，同一公网 IP 仍可能共用一个池子；\n'
                    '③ 邮箱会随每次翻译请求明文发给 MyMemory，别填公司/隐私邮箱；\n'
                    '④ 无效邮箱会被拒绝（返回 MYMEMORY WARNING）。',
                    style: TextStyle(fontSize: 11, color: _C.coral, height: 1.6),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          const Divider(height: 1, color: _C.line),
          const SizedBox(height: 12),
          const _FieldLabel('直接测试接口'),
          const SizedBox(height: 6),
          TextField(
            controller: _testCtrl,
            decoration: const InputDecoration(labelText: '要翻译的文字'),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonal(
              onPressed: _testing ? null : _runTranslateTest,
              style: FilledButton.styleFrom(
                backgroundColor: _C.surfaceHigh,
                foregroundColor: _C.gold,
                shape: RoundedRectangleBorder(borderRadius: _C.smallRadius),
              ),
              child: Text(_testing ? '调用中…' : '调用接口测试'),
            ),
          ),
          const SizedBox(height: 8),
          _resultBox(_testResult.isEmpty ? '测试结果会显示在这里' : _testResult),
        ],
      ),
    );
  }

  Widget _resultBox(String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _C.bg,
        borderRadius: _C.smallRadius,
        border: Border.all(color: _C.line),
      ),
      child: SelectableText(text, style: const TextStyle(fontSize: 12, color: _C.text)),
    );
  }

  Widget _buildStyleCard() {
    return _buildSectionCard(
      icon: Icons.text_fields_rounded,
      color: _C.teal,
      title: '字幕样式设置',
      subtitle: '字号 / 颜色 / 字体 / 透明度，即时生效',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sliderRow('字号', '${_style.fontSize.round()}', _style.fontSize, 8, 48, 40, (v) =>
              _updateStyle(() => _style.copyWith(fontSize: v))),
          const SizedBox(height: 8),
          Row(
            children: [
              const Text('字体', style: TextStyle(fontSize: 13, color: _C.text)),
              const Spacer(),
              DropdownButton<String>(
                value: _style.fontFamily,
                dropdownColor: _C.surfaceHigh,
                items: const [
                  DropdownMenuItem(value: 'normal', child: Text('默认')),
                  DropdownMenuItem(value: 'bold', child: Text('粗体')),
                  DropdownMenuItem(value: 'serif', child: Text('衬线')),
                  DropdownMenuItem(value: 'monospace', child: Text('等宽')),
                ],
                onChanged: (v) => _updateStyle(() => _style.copyWith(fontFamily: v ?? 'normal')),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const _FieldLabel('文字颜色'),
          const SizedBox(height: 6),
          _buildColorRow(
            selected: _style.textColorARGB,
            alphaIncluded: false,
            colors: const [0xFFFFFFFF, 0xFFFFF176, 0xFF81C784, 0xFF4FC3F7, 0xFFFF8A80, 0xFF000000],
            onPick: (argb) => _updateStyle(() => _style.copyWith(textColorARGB: argb)),
          ),
          const SizedBox(height: 12),
          _sliderRow('背景透明度', '${(_style.bgColorARGB >> 24) & 0xFF}',
              ((_style.bgColorARGB >> 24) & 0xFF).toDouble(), 0, 255, 51, (v) {
            final rgb = _style.bgColorARGB & 0x00FFFFFF;
            _updateStyle(() => _style.copyWith(bgColorARGB: (v.toInt() << 24) | rgb));
          }),
          const SizedBox(height: 8),
          const _FieldLabel('背景颜色'),
          const SizedBox(height: 6),
          _buildColorRow(
            selected: _style.bgColorARGB,
            alphaIncluded: true,
            colors: const [0x00000000, 0xB2000000, 0xB2262A2E, 0xB21A237E, 0xB21B5E20, 0xB24A148E],
            onPick: (argb) {
              final alpha = (_style.bgColorARGB >> 24) & 0xFF;
              final rgb = argb & 0x00FFFFFF;
              _updateStyle(() => _style.copyWith(bgColorARGB: (alpha << 24) | rgb));
            },
          ),
          const SizedBox(height: 12),
          _sliderRow('行距', _style.lineSpacing.toStringAsFixed(2), _style.lineSpacing, 0.8, 2.5, 17, (v) =>
              _updateStyle(() => _style.copyWith(lineSpacing: v))),
        ],
      ),
    );
  }

  Widget _sliderRow(String label, String valueText, double value, double min, double max, int divisions,
      void Function(double) onChanged) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Text(label, style: const TextStyle(fontSize: 13, color: _C.text)),
          const Spacer(),
          Text(valueText, style: const TextStyle(fontSize: 12, color: _C.gold)),
        ]),
        Slider(
          value: value, min: min, max: max, divisions: divisions,
          activeColor: _C.gold, inactiveColor: _C.line,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _buildLanguageDropdown({
    required String label,
    required String value,
    required void Function(String) onChanged,
  }) {
    final entries = TranslateSettings.languages.entries
        .map((e) => MapEntry(e.value, e.key))
        .toList();
    if (!entries.any((e) => e.key == value)) {
      entries.add(MapEntry(value, value));
    }
    return DropdownButtonFormField<String>(
      initialValue: value,
      isDense: true,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: entries
          .map((e) => DropdownMenuItem<String>(value: e.key, child: Text(e.value)))
          .toList(),
      onChanged: (v) => onChanged(v ?? value),
    );
  }

  Widget _buildColorRow({
    required int selected,
    required bool alphaIncluded,
    required List<int> colors,
    required void Function(int) onPick,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: colors.map((c) {
        final selectedCmp = alphaIncluded ? (c & 0x00FFFFFF) : c;
        final currentCmp = alphaIncluded ? (selected & 0x00FFFFFF) : selected;
        final isSel = selectedCmp == currentCmp;
        return GestureDetector(
          onTap: () => onPick(c),
          child: Container(
            width: 36, height: 36,
            decoration: BoxDecoration(
              color: Color(c),
              border: Border.all(color: isSel ? _C.gold : _C.line, width: isSel ? 3 : 1),
              borderRadius: _C.smallRadius,
            ),
            child: c == 0x00000000
                ? const Icon(Icons.do_not_disturb, size: 16, color: _C.textSub)
                : null,
          ),
        );
      }).toList(),
    );
  }

  Widget _buildUpdateCard() {
    final hasNewer = _release != null &&
        _updater.isNewer(_release!.version, _appVersion.replaceAll(RegExp(r'^v|\s\(.*'), ''));
    return _buildSectionCard(
      icon: Icons.system_update_rounded,
      color: _C.teal,
      title: '软件更新',
      subtitle: '当前版本 $_appVersion',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '检查新版本并直接安装，不用再手动传安装包。',
            style: TextStyle(fontSize: 11, color: _C.textSub, height: 1.5),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonal(
              onPressed: _checkingUpdate ? null : _checkUpdate,
              style: FilledButton.styleFrom(
                backgroundColor: _C.surfaceHigh,
                foregroundColor: _C.teal,
                shape: RoundedRectangleBorder(borderRadius: _C.smallRadius),
              ),
              child: Text(_checkingUpdate ? '检查中…' : '检查更新'),
            ),
          ),
          if (_updateStatus.isNotEmpty) ...[
            const SizedBox(height: 10),
            _resultBox(_updateStatus),
          ],
          if (_downloading) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(value: _downloadProgress, color: _C.teal),
          ],
          if (hasNewer && !_downloading) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _downloadAndInstall,
                icon: const Icon(Icons.download_rounded),
                label: const Text('下载并安装'),
                style: FilledButton.styleFrom(
                  backgroundColor: _C.gold,
                  foregroundColor: _C.bg,
                  shape: RoundedRectangleBorder(borderRadius: _C.smallRadius),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDiagnosticsCard() {
    return _buildSectionCard(
      icon: Icons.bug_report_rounded,
      color: _C.coral,
      title: '自检诊断',
      subtitle: '音频块 / 峰值 / 原生日志',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonal(
              onPressed: _runSelfTest,
              style: FilledButton.styleFrom(
                backgroundColor: _C.surfaceHigh,
                foregroundColor: _C.teal,
                shape: RoundedRectangleBorder(borderRadius: _C.smallRadius),
              ),
              child: const Text('测试引擎'),
            ),
          ),
          const SizedBox(height: 10),
          Text(_selfTest, style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: _C.text)),
          const SizedBox(height: 10),
          const Divider(height: 1, color: _C.line),
          const SizedBox(height: 10),
          // Only this text rebuilds on the 500ms timer — no full-page setState.
          ValueListenableBuilder<String>(
            valueListenable: _diagText,
            builder: (_, text, _) => Text(
              text.isEmpty ? _pipeline.diagnostics : text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: _C.textSub),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 6),
          child: Text('字幕预览', style: TextStyle(fontSize: 13, color: _C.textSub)),
        ),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 70),
          padding: const EdgeInsets.all(14),
          decoration: _C.card(),
          child: SelectableText(
            _translated.isEmpty ? '中文字幕会显示在这里' : _translated,
            style: const TextStyle(fontSize: 18, color: _C.text, height: 1.5),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.all(12),
          decoration: _C.card(),
          child: SelectableText(
            _source.isEmpty ? '识别原文…' : _source,
            style: const TextStyle(fontSize: 13, color: _C.textSub, height: 1.5),
          ),
        ),
      ],
    );
  }
}

class _FieldLabel extends StatelessWidget {
  final String text;
  const _FieldLabel(this.text);
  @override
  Widget build(BuildContext context) => Text(
        text,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: _C.text),
      );
}
