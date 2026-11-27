import 'dart:async';
import 'package:flutter_tts/flutter_tts.dart';

abstract interface class TrainingSpeechEngine {
  Future<void> initialize();

  /// Completes when the utterance finishes, not when it is queued.
  Future<void> speak(String text);
  Future<void> stop();
}

/// Training-only system TTS. No microphone, ASR, or network service is opened here.
/// An installed system TTS engine may itself use network-backed voices.
class TrainingSpeech {
  TrainingSpeech({
    TrainingSpeechEngine? engine,
    Duration Function()? now,
    this.cooldown = const Duration(seconds: 5),
    this.operationTimeout = const Duration(seconds: 5),
  }) : _engine = engine ?? _SystemTrainingTts(),
       _now = now ?? _monotonicClock();

  final TrainingSpeechEngine _engine;
  final Duration Function() _now;
  final Duration cooldown;
  final Duration operationTimeout;
  Future<void>? _initialization;
  Future<void> _stopBarrier = Future<void>.value();
  Duration? _lastStarted;
  bool _busy = false;
  bool _disposed = false;
  int _generation = 0;

  static Duration Function() _monotonicClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsed;
  }

  /// Busy and cooling-down offers are dropped, never replayed.
  void offer(String text, {required bool Function() stillRelevant}) {
    if (_disposed || _busy || text.isEmpty) return;
    final last = _lastStarted;
    if (last != null && _now() - last < cooldown) return;
    _busy = true;
    unawaited(_speak(text, stillRelevant, _generation));
  }

  void cancel() {
    _generation++;
    _stopBarrier = Future.wait<void>([
      _stopBarrier,
      _stopSafely(),
    ]).then((_) {});
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancel();
  }

  Future<void> _speak(
    String text,
    bool Function() stillRelevant,
    int generation,
  ) async {
    try {
      await (_initialization ??= _engine.initialize().timeout(
        operationTimeout,
      ));
      await _stopBarrier;
      if (generation != _generation || !stillRelevant()) return;
      _lastStarted = _now();
      await _engine.speak(text).timeout(operationTimeout);
    } catch (_) {
      // A failed voice must never break counting or keep playing after timeout.
      if (generation == _generation) {
        _initialization = null;
        await _stopSafely();
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _stopSafely() async {
    try {
      await _engine.stop().timeout(operationTimeout);
    } catch (_) {
      // Missing/failed platform TTS is non-fatal; visual feedback remains usable.
    }
  }
}

class _SystemTrainingTts implements TrainingSpeechEngine {
  final FlutterTts _tts = FlutterTts();

  @override
  Future<void> initialize() async {
    final language = await _tts.setLanguage('zh-CN');
    if (language == 0) throw StateError('Chinese TTS voice unavailable');
    await _tts.setSpeechRate(0.55);
    await _tts.setVolume(1.0);
    await _tts.awaitSpeakCompletion(true);
  }

  @override
  Future<void> speak(String text) async {
    final result = await _tts.speak(text);
    if (result == 0) throw StateError('TTS rejected utterance');
  }

  @override
  Future<void> stop() async {
    await _tts.stop();
  }
}
