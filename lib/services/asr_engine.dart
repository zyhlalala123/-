import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Wraps sherpa-onnx streaming (online) ASR.
class AsrEngine {
  sherpa.OnlineRecognizer? _recognizer;
  sherpa.OnlineStream? _stream;
  bool _initialized = false;

  bool get isInitialized => _initialized;

  /// Copies the bundled model files out of the APK asset bundle into the app's
  /// private directory, because the native library needs real filesystem paths.
  Future<void> init() async {
    if (_initialized) return;
    await sherpa.initBindingsAsync();

    final dir = await getApplicationDocumentsDirectory();
    final modelDir = Directory('${dir.path}/sherpa-en');
    if (!modelDir.existsSync()) modelDir.createSync(recursive: true);

    const files = [
      'encoder-epoch-99-avg-1.int8.onnx',
      'decoder-epoch-99-avg-1.onnx',
      'joiner-epoch-99-avg-1.int8.onnx',
      'tokens.txt',
    ];
    for (final name in files) {
      final target = File('${modelDir.path}/$name');
      if (target.existsSync() && target.lengthSync() > 0) continue;
      final data = await rootBundle.load('assets/models/$name');
      await target.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    }

    final model = sherpa.OnlineModelConfig(
      transducer: sherpa.OnlineTransducerModelConfig(
        encoder: '${modelDir.path}/encoder-epoch-99-avg-1.int8.onnx',
        decoder: '${modelDir.path}/decoder-epoch-99-avg-1.onnx',
        joiner: '${modelDir.path}/joiner-epoch-99-avg-1.int8.onnx',
      ),
      tokens: '${modelDir.path}/tokens.txt',
      numThreads: 2,
      provider: 'cpu',
      debug: false,
      // Standard transducer: leave modelType empty so sherpa-onnx auto-detects.
    );

    _recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: model,
        decodingMethod: 'greedy_search',
        enableEndpoint: true,
        // Balanced for TV dialogue: default rule1=2.4s is too slow (sentences
        // pile up), but 0.5s is too eager (a pause between words splits a
        // sentence into fragments like "this." / "i." / "the."). 1.2s / 0.8s
        // ends a sentence on a real pause without chopping mid-phrase.
        rule1MinTrailingSilence: 1.2,
        rule2MinTrailingSilence: 0.8,
        rule3MinUtteranceLength: 10,
      ),
    );
    _stream = _recognizer!.createStream();
    _initialized = true;
  }

  /// Feeds one chunk of mono 16kHz float samples and returns the current text
  /// plus whether an endpoint (utterance boundary) was detected.
  Map<String, dynamic> acceptChunk(Float32List samples) {
    if (!_initialized || _recognizer == null || _stream == null) {
      return {'text': '', 'endpoint': false};
    }
    _stream!.acceptWaveform(samples: samples, sampleRate: 16000);
    while (_recognizer!.isReady(_stream!)) {
      _recognizer!.decode(_stream!);
    }
    final text = _recognizer!.getResult(_stream!).text.trim();
    final endpoint = _recognizer!.isEndpoint(_stream!);
    if (endpoint) {
      _recognizer!.reset(_stream!);
    }
    return {'text': text, 'endpoint': endpoint};
  }

  void dispose() {
    _stream?.free();
    _recognizer?.free();
    _stream = null;
    _recognizer = null;
    _initialized = false;
  }
}
