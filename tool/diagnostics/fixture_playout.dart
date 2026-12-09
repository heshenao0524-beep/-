import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_lina/voice/live/audio_sink.dart';

/// Offline 24 kHz queue for *synthetic-input* acceptance only. Retains the
/// gaps between clips and removes unplayed samples on flush. Not a device tap.
class FixturePlayout implements AudioSink {
  FixturePlayout(this.nowMs, {this.outputLagMs = 0}) : assert(outputLagMs >= 0);
  final int Function() nowMs;
  // Optional controlled output-device latency for the tail-only experiment.
  // Does not slow the transport, model or production bridge.
  final int outputLagMs;
  int? _start;
  int _tail = 0;
  int _submitted = 0, _flushed = 0;
  final _pcm = Uint8List(48000 * 90);
  final _buffers = <({int from, int to})>[];

  void begin() {
    if (_start != null) throw StateError('Capture already started');
    _start = nowMs();
  }

  int get _head => ((nowMs() - _start!) * 48).clamp(0, _pcm.length);

  int _queued(int head) =>
      _buffers.fold(0, (n, b) => n + (b.to - head.clamp(b.from, b.to)));

  /// Distinguishes an audible fixture tail from queued padding alone.
  /// No gate in the product uses this measurement.
  int get queuedPeak {
    if (_start == null) return 0;
    final data = ByteData.sublistView(_pcm);
    final head = _head;
    var peak = 0;
    for (final b in _buffers) {
      for (var i = head.clamp(b.from, b.to); i < b.to; i += 2) {
        final v = data.getInt16(i, Endian.little).abs();
        if (v > peak) peak = v;
      }
    }
    return peak;
  }

  /// Media durations, not wall time: an empty queue during a gap is zero,
  /// and flushed samples are not counted as played. No device is involved.
  ({int submittedMs, int queuedMs, int playedMs, int flushedMs}) get snapshot {
    final queued = _start == null ? 0 : _queued(_head);
    return (
      submittedMs: _submitted ~/ 48,
      queuedMs: queued ~/ 48,
      playedMs: (_submitted - queued - _flushed) ~/ 48,
      flushedMs: _flushed ~/ 48,
    );
  }

  @override
  void write(Uint8List pcm16) {
    if (_start == null) return;
    final head = _head + outputLagMs * 48;
    final from = _tail < head ? head : _tail;
    final to = from + pcm16.length;
    if (to > _pcm.length) throw StateError('Synthetic capture is full');
    _pcm.setRange(from, to, pcm16);
    _tail = to;
    _buffers.add((from: from, to: to));
    _submitted += pcm16.length;
  }

  @override
  Future<void> flush() async {
    if (_start == null) return;
    final head = _head;
    if (head < _tail) {
      _flushed += _queued(head);
      _buffers.clear();
      _pcm.fillRange(head, _tail, 0);
      _tail = head;
    }
  }

  Future<void> save(String path) async {
    final n = _head; // Don't claim queued future samples have been heard.
    final header = ByteData(44);
    final bytes = header.buffer.asUint8List();
    void tag(int at, String text) => bytes.setRange(at, at + 4, text.codeUnits);
    void u16(int at, int v) => header.setUint16(at, v, Endian.little);
    void u32(int at, int v) => header.setUint32(at, v, Endian.little);
    tag(0, 'RIFF');
    u32(4, 36 + n);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    u32(16, 16);
    u16(20, 1);
    u16(22, 1);
    u32(24, 24000);
    u32(28, 48000);
    u16(32, 2);
    u16(34, 16);
    tag(36, 'data');
    u32(40, n);
    final file = File(path);
    await file.create(exclusive: true);
    final out = file.openWrite();
    out.add(bytes);
    out.add(Uint8List.sublistView(_pcm, 0, n));
    await out.close();
  }
}
