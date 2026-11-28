import 'dart:async';
import 'dart:isolate';

import 'fitness_session.dart';

class FitnessWorker {
  final ReceivePort _receive = ReceivePort();
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  final Completer<SendPort?> _ready = Completer<SendPort?>();
  Isolate? _isolate;
  StreamSubscription<dynamic>? _subscription;
  int _id = 0;
  Object? _terminalError;

  /// [view] defaults to the action's own `required_view`, so a back-view action such as
  /// rear_delt_fly is not forced into the front view.
  static Future<FitnessWorker> start(
    Map<String, dynamic> config, {
    String? view,
    void Function(SendPort) entryPoint = _main,
  }) async {
    final resolvedView =
        view ??
        ((config['action'] as Map?)?['required_view'] as String?) ??
        'front';
    final worker = FitnessWorker();
    worker._subscription = worker._receive.listen((message) {
      // Register both notifications at spawn so even a pre-handshake crash
      // releases the initialization request.
      if (message == null) {
        worker._close(StateError('训练识别进程意外退出'));
        return;
      }
      if (message is List) {
        worker._close(RemoteError(message[0] as String, message[1] as String));
        return;
      }
      if (message is SendPort) {
        worker._ready.complete(message);
        return;
      }
      final reply = message as Map;
      final pending = worker._pending.remove(reply['id']);
      if (reply['error'] != null) {
        pending?.completeError(StateError(reply['error'] as String));
      } else {
        pending?.complete(Map<String, dynamic>.from(reply['data'] as Map));
      }
    });
    try {
      final port = worker._receive.sendPort;
      worker._isolate = await Isolate.spawn(
        entryPoint,
        port,
        onError: port,
        onExit: port,
      );
      await worker.command('initialize', {
        'config': config,
        'view': resolvedView,
      });
    } catch (_) {
      worker.dispose();
      rethrow;
    }
    return worker;
  }

  /// 逐帧命令的超时：识别进程卡死时不能让请求永远挂着。
  static const frameTimeout = Duration(seconds: 2);

  /// 初始化、收尾等命令要加载配置或汇总整组数据，给得长一些。
  static const longTimeout = Duration(seconds: 10);

  /// 命令的默认超时：帧命令短，其余命令长。
  static Duration timeoutFor(String type) =>
      type == 'frame' ? frameTimeout : longTimeout;

  /// 超时抛出 [TimeoutException]，只让这一个请求失败；迟到的回复会被忽略。
  Future<Map<String, dynamic>> command(
    String type,
    Map<String, dynamic> data, {
    Duration? timeout,
  }) async {
    if (_terminalError case final error?) throw error;
    final limit = timeout ?? timeoutFor(type);
    final port = await _ready.future.timeout(
      limit,
      onTimeout: () => throw TimeoutException('训练识别进程没有响应', limit),
    );
    if (_terminalError case final error?) throw error;
    final id = ++_id, pending = Completer<Map<String, dynamic>>();
    _pending[id] = pending;
    port!.send({'id': id, 'type': type, 'data': data});
    return pending.future.timeout(
      limit,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException('训练识别进程没有响应：$type', limit);
      },
    );
  }

  void dispose() => _close(StateError('训练已经结束'));

  void _close(Object error) {
    if (_terminalError != null) return;
    _terminalError = error;
    _isolate?.kill(priority: Isolate.immediate);
    _subscription?.cancel();
    _receive.close();
    if (!_ready.isCompleted) _ready.complete(null);
    for (final pending in _pending.values) {
      pending.completeError(error);
    }
    _pending.clear();
  }

  static void _main(SendPort output) {
    final input = ReceivePort();
    output.send(input.sendPort);
    FitnessSession? session;
    input.listen((dynamic raw) {
      final message = raw as Map,
          data = Map<String, dynamic>.from(message['data'] as Map);
      try {
        final watch = Stopwatch()..start();
        Map<String, dynamic> result;
        switch (message['type']) {
          case 'initialize':
            session = FitnessSession(
              Map<String, dynamic>.from(data['config'] as Map),
              view: data['view'] as String,
            );
            result = {'ready': true};
          case 'frame':
            result = session!.update(data);
          case 'captureReference':
            result = session!.captureReference();
          case 'finish':
            result = session!.finish(data['reason'] as String);
          default:
            throw ArgumentError('未知训练命令');
        }
        result['processing_us'] = watch.elapsedMicroseconds;
        output.send({'id': message['id'], 'data': result});
      } catch (error, stack) {
        output.send({'id': message['id'], 'error': '$error\n$stack'});
      }
    });
  }
}
