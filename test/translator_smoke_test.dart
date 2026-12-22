import 'package:flutter_test/flutter_test.dart';
import 'package:realtime_subtitle/services/settings.dart';
import 'package:realtime_subtitle/services/translator.dart';

void main() {
  test('baidu auth failure surfaces a concrete reason and keeps original', () async {
    final t = Translator(
      settings: TranslateSettings(
        provider: 'baidu',
        appId: '20260000000000000',
        apiKey: 'invalid-secret-for-smoke-test',
        from: 'en',
        to: 'zh-CN',
      ),
    );
    final diag = <String>[];
    t.onDiag = diag.add;
    try {
      await t.translateStrict('Hello world');
      fail('expected TranslationException');
    } on TranslationException catch (e) {
      expect(e.message, isNotEmpty);
      print('strict error: ${e.message}');
    }
    final fallback = await t.translate('Hello world');
    expect(fallback, 'Hello world');
    expect(diag, isNotEmpty);
    print('diag: ${diag.join(' | ')}');
    t.dispose();
  });
}
