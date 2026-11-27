// 千问实时接口实测脚本（M0/M1 用，不属于 App）。
//
// 用法：
//   QWEN_WS_URL='wss://...?model=...' QWEN_TOKEN='st-...' \
//     dart run tool/qwen_probe.dart
//
// 令牌只从环境变量读取，不写文件、不打印。
// 输出：每个实验观察到的事件类型、耗时（毫秒）和结论。
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';

late WebSocket socket;
final events = StreamController<Map<String, dynamic>>.broadcast();
final watch = Stopwatch()..start();

void send(Map<String, Object?> e) => socket.add(jsonEncode(e));

/// 收集 [window] 内的事件，遇到 [stopOn] 提前结束。
Future<List<(int, Map<String, dynamic>)>> collect(
  Duration window, {
  Set<String> stopOn = const {},
}) async {
  final out = <(int, Map<String, dynamic>)>[];
  final done = Completer<void>();
  final sub = events.stream.listen((e) {
    out.add((watch.elapsedMilliseconds, e));
    if (stopOn.contains(e['type'])) done.complete();
  });
  await Future.any([done.future, Future<void>.delayed(window)]);
  await sub.cancel();
  return out;
}

String types(List<(int, Map<String, dynamic>)> list) =>
    {for (final e in list) '${e.$2['type']}'}.join(', ');

Future<void> main() async {
  final url = Platform.environment['QWEN_WS_URL'];
  final token = Platform.environment['QWEN_TOKEN'];
  if (url == null || token == null) {
    stderr.writeln('请设置环境变量 QWEN_WS_URL 和 QWEN_TOKEN');
    exit(2);
  }
  final model = Uri.parse(url).queryParameters['model'];
  print('模型参数：$model');
  socket = await WebSocket.connect(
    url,
    headers: {'Authorization': 'Bearer $token'},
  );
  socket.listen((raw) {
    if (raw is! String) return;
    final d = jsonDecode(raw);
    if (d is Map<String, dynamic>) events.add(d);
  }, onDone: () => print('连接关闭 code=${socket.closeCode}'));

  await expConnect();
  await expTools();
  await expCancel();
  await expLatency();
  await expSilentInput();
  await socket.close();
  exit(0);
}

void say(String title, String result) => print('\n== $title ==\n$result');

/// 实验 1：session.update 带 tools 是否被接受，有没有报错。
Future<void> expConnect() async {
  final got = collect(const Duration(seconds: 3));
  send({
    'type': 'session.update',
    'session': {
      'modalities': ['audio', 'text'],
      'voice': 'longanqian',
      'instructions': '你是健身教练，回答不超过十个字。',
      'turn_detection': null,
      'input_audio_transcription': {'language': 'zh'},
      'tools': [
        {
          'type': 'function',
          'name': 'start_set',
          'description': '用户说准备好了、开始时调用',
          'parameters': {'type': 'object', 'properties': {}},
        },
      ],
    },
  });
  final list = await got;
  final errors = list.where((e) => e.$2['type'] == 'error').toList();
  say(
    '1 连接与 session.update（含 tools）',
    '收到事件：${types(list)}\n'
    '${errors.isEmpty ? "无 error，tools 字段被接受" : "错误：${errors.map((e) => e.$2['error']).join(' | ')}"}',
  );
}

/// 实验 2：模型是否发出工具调用，并能接收工具结果后继续说话。
Future<void> expTools() async {
  send({
    'type': 'conversation.item.create',
    'item': {
      'type': 'message',
      'role': 'user',
      'content': [
        {'type': 'input_text', 'text': '我准备好了，开始吧'},
      ],
    },
  });
  send({'type': 'response.create'});
  final list = await collect(
    const Duration(seconds: 10),
    stopOn: {'response.done'},
  );
  final callEvents = list.where((e) {
    final t = '${e.$2['type']}';
    return t.contains('function_call') || e.$2['name'] == 'start_set';
  }).toList();
  final buf = StringBuffer('全部事件：${types(list)}\n');
  if (callEvents.isEmpty) {
    buf.write('没有看到工具调用事件。可能不支持，或者模型没有选择调用。');
  } else {
    for (final e in callEvents) {
      buf.writeln('工具相关事件 ${e.$2['type']}：${jsonEncode(e.$2)}');
    }
    final done = callEvents
        .where((e) => '${e.$2['type']}'.endsWith('arguments.done'))
        .toList();
    final callId = done.isEmpty ? null : done.first.$2['call_id'];
    if (callId != null) {
      send({
        'type': 'conversation.item.create',
        'item': {
          'type': 'function_call_output',
          'call_id': callId,
          'output': jsonEncode({'ok': true}),
        },
      });
      send({'type': 'response.create'});
      final after = await collect(
        const Duration(seconds: 10),
        stopOn: {'response.done'},
      );
      buf.write('回传结果后事件：${types(after)}');
    }
  }
  say('2 工具调用', buf.toString());
}

void ask(String text) {
  send({
    'type': 'conversation.item.create',
    'item': {
      'type': 'message',
      'role': 'user',
      'content': [
        {'type': 'input_text', 'text': text},
      ],
    },
  });
  send({'type': 'response.create'});
}

bool isAudio(Map<String, dynamic> e) => e['type'] == 'response.audio.delta';

/// 实验 3：response.cancel 是否有效，取消后是否还有音频漏出，
/// 以及取消后立刻 response.create 的首包延迟。
Future<void> expCancel() async {
  ask('请详细介绍一下卧推的动作要点，说得长一点');
  final first = await collect(
    const Duration(seconds: 8),
    stopOn: {'response.audio.delta'},
  );
  if (!first.any((e) => isAudio(e.$2))) {
    say('3 取消回复', '没有收到音频，无法测试取消。收到：${types(first)}');
    return;
  }
  final cancelAt = watch.elapsedMilliseconds;
  send({'type': 'response.cancel'});
  final afterCancel = await collect(const Duration(seconds: 3));
  final leaked = afterCancel.where((e) => isAudio(e.$2)).length;
  final cancelEvents = afterCancel
      .where((e) => '${e.$2['type']}'.contains('cancel') ||
          e.$2['type'] == 'response.done' ||
          e.$2['type'] == 'error')
      .map((e) => jsonEncode(e.$2))
      .join('\n  ');

  final t = watch.elapsedMilliseconds;
  ask('七');
  final next = await collect(
    const Duration(seconds: 8),
    stopOn: {'response.audio.delta'},
  );
  final firstAudio = next.where((e) => isAudio(e.$2)).toList();
  say(
    '3 取消回复',
    '取消后 3 秒内仍收到音频包：$leaked 个（0 表示取消干净）\n'
    '取消相关事件：\n  ${cancelEvents.isEmpty ? "无" : cancelEvents}\n'
    '取消后立刻发新回复，首包延迟：'
    '${firstAudio.isEmpty ? "没有收到音频" : "${firstAudio.first.$1 - t} 毫秒"}'
    '（取消发出于 $cancelAt ms）',
  );
}

/// 实验 4：显式 response.create 到首个音频包的延迟，重复 5 次。
Future<void> expLatency() async {
  final samples = <int>[];
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(seconds: 1));
    final t = watch.elapsedMilliseconds;
    ask('${i + 1}');
    final got = await collect(
      const Duration(seconds: 8),
      stopOn: {'response.done'},
    );
    final audio = got.where((e) => isAudio(e.$2)).toList();
    if (audio.isNotEmpty) samples.add(audio.first.$1 - t);
  }
  samples.sort();
  say(
    '4 首包延迟（create 到首个音频包）',
    '样本（毫秒，升序）：$samples\n'
    '${samples.isEmpty ? "无数据" : "中位 ${samples[samples.length ~/ 2]}，最大 ${samples.last}"}\n'
    '注意：这是服务端往返加生成，不含蓝牙耳机延迟；方案要求端到端 P90 ≤ 1200。',
  );
}

/// 实验 5：关闭 VAD 后推音频，不 commit、不 create，是否会自动回复。
/// 再试 commit 但不 create：是否产出转写而不产生回复。
/// 这里用静音，所以转写可能为空，主要看有没有自动 response。
Future<void> expSilentInput() async {
  final silence = base64Encode(List<int>.filled(3200, 0)); // 100ms 16k PCM16
  final pushing = collect(const Duration(seconds: 4));
  for (var i = 0; i < 20; i++) {
    send({'type': 'input_audio_buffer.append', 'audio': silence});
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  final noCommit = await pushing;
  final auto1 = noCommit.where((e) => '${e.$2['type']}'.startsWith('response.'));

  send({'type': 'input_audio_buffer.commit'});
  final committed = await collect(const Duration(seconds: 4));
  final auto2 =
      committed.where((e) => '${e.$2['type']}'.startsWith('response.'));

  say(
    '5 关闭 VAD 后收音',
    '只推音频不 commit：自动产生 response 事件 ${auto1.length} 个（0 表示不会自动回复）\n'
    'commit 后：事件 ${types(committed)}；自动 response 事件 ${auto2.length} 个\n'
    '说明：静音可能没有转写，真实语音下需要再测一次，确认转写事件名是否为 '
    'conversation.item.input_audio_transcription.completed。',
  );
}
