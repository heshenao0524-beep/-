# 千问实时语音直连 WebSocket 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用官方 WebSocket 接口替换 NUI SDK，让轮次判定和打断由服务端 `smart_turn_v2` 裁决，打断后不复述。

**Architecture:** 新增三层：`realtime_socket.dart`（WebSocket 通道 + 凭证）、`realtime_session.dart`（协议层：建会话、音频切片、事件解析、对话历史）、`qwen_realtime_bridge.dart`（会话桥，实现现有 `RealtimeBridge` 接口，保留发声槽/优先级/泄露拦截/延迟统计）。录音改用系统回声消除，播放插件加 `clear`（打断不销毁 AudioTrack）。三个入口（通话、训练教练、AI 指导页）只换实现，接口不变；迁完删除 NUI SDK。

**Tech Stack:** Flutter / Dart，`dart:io` WebSocket，`record` 6.2.1，本地修改版 `flutter_pcm_sound`，阿里云百炼 Qwen-Audio-Realtime。

**Spec:** `docs/superpowers/specs/2026-11-30-qwen-realtime-websocket-design.md`

## Global Constraints

- **不提交**：用户的规定是「不要求就不 commit」。本计划每个任务以测试通过为完成标志，**任何步骤都不要执行 `git commit` / `git add`**，除非用户明确要求。工作区有大量未提交改动，不要 `git stash` / `git checkout` / `git reset`。
- **不记录密钥**：读 `.env`、日志时把 KEY / SECRET / TOKEN / PASSWORD / DSN 的值打码；长期 Key 只能通过本机 `--dart-define=LINA_QWEN_API_KEY=...` 注入，不进仓库、不进日志、不进计划。
- **不操作手机界面**：用户在用手机时不驱动屏幕；先看只读日志（`adb -s R5CY41X5AXR logcat -d`）。装包前先确认没有通话/训练在进行。不装额外 App，不替用户输密码/验证码。
- 模型固定 `qwen-audio-3.1-realtime-flash`；输入 PCM 16 kHz 16 bit 单声道，输出 PCM 24 kHz 16 bit 单声道。
- 全双工入口 `turn_detection = {"type":"smart_turn_v2"}`；对话页 `turn_detection = null`；转写语言 `zh`。
- 用户插话（服务端 `speech_started`）时**不**发 `response.cancel`，由服务端自己取消；只有 App 主动打断（泄露拦截、新观察替换、过期作废、只取转写模式）且回复在生成中才发。静音只是不出声，不取消生成。
- 代码风格：最小改动；只在「为什么」不明显时写一行中文注释；不写多行注释块；不加兜底、不加向后兼容层；中文回复、简洁。
- 每个任务的验证命令：`flutter test <文件>` 必须先看到失败（红）再看到通过（绿）；最后 `flutter test`（改前 1416 个全过）和 `dart analyze` 零问题。
- **上线顺序是硬门槛**：Task 1 的真机回声消除验证不通过，不进入 Task 2 之后的步骤。

## 文件结构

| 文件 | 动作 | 职责 |
|---|---|---|
| `lib/coach/coach_runtime.dart` | 修改 | `RecordMicInput.config` 改系统回声消除；桥接实现换名 |
| `packages/flutter_pcm_sound/`（Dart / Android / iOS） | 修改 | 加 `clear`；iOS 语音通话模式 |
| `lib/voice/realtime/pcm_player_sink.dart` | 修改 | `PcmEngine.clear()`；`flush()` 清缓冲 + 20 ms 淡出，不再 `release` |
| `lib/voice/realtime/realtime_socket.dart` | 新建 | `RealtimeTransport`、`openQwenSocket`、调试 Key 备用 |
| `lib/voice/realtime/realtime_session.dart` | 新建 | `RealtimeEvent`、`parseRealtimeEvent`、`RealtimeSession` |
| `lib/voice/realtime/heard_up_to.dart` | 新建 | 「用户只听到哪」截断、打断提示语 |
| `lib/voice/realtime/qwen_realtime_bridge.dart` | 新建 | `QwenRealtimeBridge implements RealtimeBridge` |
| `lib/voice/realtime/realtime_chat_client.dart` | 新建 | `RealtimeChatClient`（对话页，按住说话） |
| `lib/voice/realtime/realtime_bridge.dart` | 修改 | 公共常量；`nuiSessionStartTimeout` 平移到旧 NUI 文件（Task 10 随文件移出） |
| `lib/call/call_session.dart`、`lib/pages/coach/ai_coach_page.dart`、`lib/coach/coach_prompts.dart` | 修改 | 接入新实现；提示词规则 |
| `lib/voice/realtime/nui_realtime_bridge.dart`、`nui_chat_client.dart`、`packages/lina_realtime_nui/` 及对应测试 | 移出仓库 | Task 10（真机验收通过后） |

---

### Task 1: 录音改用系统回声消除（真机验证点）

NUI SDK 卸掉后没有端侧 AEC 了，改用系统自带的。这一步只改录音配置，先在现有 SDK 版本上验证：Lina 说话时她的声音不会被当成用户开口。

**Files:**
- Modify: `lib/coach/coach_runtime.dart:63-76`
- Modify: `packages/flutter_pcm_sound/ios/Classes/FlutterPcmSoundPlugin.m:111-131`
- Test: `test/coach/record_mic_config_test.dart`

- [ ] **Step 1: 把第二个测试改成要求系统回声消除**

把 `test/coach/record_mic_config_test.dart` 里第二个测试整体替换为：

```dart
  test('音源用语音通话模式，开系统回声消除和降噪', () {
    final cfg = RecordMicInput.config;
    final android = cfg.androidConfig;

    expect(android.audioSource, AndroidAudioSource.voiceCommunication);
    expect(cfg.echoCancel, isTrue);
    expect(cfg.noiseSuppress, isTrue);
    expect(cfg.iosConfig.categoryOptions, contains(IosAudioCategoryOption.defaultToSpeaker));
  });
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/coach/record_mic_config_test.dart`
Expected: FAIL，`audioSource` 仍是 `defaultSource`、`echoCancel` 为 false。

- [ ] **Step 3: 改录音配置**

`lib/coach/coach_runtime.dart` 把第 63–76 行的注释和 `config` 替换为：

```dart
  /// 回声消除交给系统：录音源用语音通话模式，系统的 AEC 才会把扬声器里
  /// Lina 的声音从麦克风里减掉（播放端同样走通话通道，见 PcmPlayerSink）。
  /// 进通话模式并保持外放：否则她的声音会走听筒，手机拿开就听不见。
  /// 录音停止时插件会把模式和扬声器恢复原样。
  static const config = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    echoCancel: true,
    noiseSuppress: true,
    androidConfig: AndroidRecordConfig(
      audioSource: AndroidAudioSource.voiceCommunication,
      audioManagerMode: AudioManagerMode.modeInCommunication,
      speakerphone: true,
    ),
    iosConfig: IosRecordConfig(
      categoryOptions: [
        IosAudioCategoryOption.defaultToSpeaker,
        IosAudioCategoryOption.allowBluetooth,
        IosAudioCategoryOption.allowBluetoothA2DP,
      ],
    ),
  );
```

- [ ] **Step 4: iOS 播放端设语音通话模式**

iOS 的系统回声消除只在 `playAndRecord` 类别加 `voiceChat` 模式下生效。`packages/flutter_pcm_sound/ios/Classes/FlutterPcmSoundPlugin.m` 第 111–131 行现在是：

```objc
            // Set the AVAudioSession category based on the string value
            NSError *error = nil;
            [[AVAudioSession sharedInstance] setCategory:category error:&error];
            if (error) {
                NSLog(@"Error setting AVAudioSession category: %@", error);
                result([FlutterError errorWithCode:@"AVAudioSessionError" 
                                        message:@"Error setting AVAudioSession category" 
                                        details:[error localizedDescription]]);
                return;
            }
            
            // Activate the audio session
            [[AVAudioSession sharedInstance] setActive:YES error:&error];
            if (error) {
                NSLog(@"Error activating AVAudioSession: %@", error);
                result([FlutterError errorWithCode:@"AVAudioSessionError" 
                                        message:@"Error activating AVAudioSession" 
                                        details:[error localizedDescription]]);
                return;
            }
```

整段替换为（只在两个块之间多了 `setMode` 一段，其余不变）：

```objc
            // Set the AVAudioSession category based on the string value
            NSError *error = nil;
            [[AVAudioSession sharedInstance] setCategory:category error:&error];
            if (error) {
                NSLog(@"Error setting AVAudioSession category: %@", error);
                result([FlutterError errorWithCode:@"AVAudioSessionError" 
                                        message:@"Error setting AVAudioSession category" 
                                        details:[error localizedDescription]]);
                return;
            }

            // 语音通话模式：录音端的系统回声消除才会生效。
            if ([iosAudioCategory isEqualToString:@"playAndRecord"]) {
                // 用独立的 error：setActive 成功不保证清空出参，共用会误判激活失败。
                NSError *modeError = nil;
                [[AVAudioSession sharedInstance] setMode:AVAudioSessionModeVoiceChat error:&modeError];
                if (modeError) {
                    NSLog(@"Error setting AVAudioSession mode: %@", modeError);
                }
            }
            
            // Activate the audio session
            [[AVAudioSession sharedInstance] setActive:YES error:&error];
            if (error) {
                NSLog(@"Error activating AVAudioSession: %@", error);
                result([FlutterError errorWithCode:@"AVAudioSessionError" 
                                        message:@"Error activating AVAudioSession" 
                                        details:[error localizedDescription]]);
                return;
            }
```

- [ ] **Step 5: 运行确认通过**

Run: `flutter test test/coach/record_mic_config_test.dart`
Expected: PASS，2 个测试。

iOS 的 `IosAudioCategoryOption` 没有回声消除选项（1.6.0 已核）：iOS 侧 AEC 由 `echoCancel: true`（record_ios 调 `setVoiceProcessingEnabled`）加 Step 4 的 voiceChat 模式生效，categoryOptions 只管外放和蓝牙路由。

- [ ] **Step 6: 打包装到真机，请用户打一通电话**

先问用户是否方便、现在没有通话或训练在进行，再执行：

```bash
flutter build apk --debug && adb -s R5CY41X5AXR install -r build/app/outputs/flutter-apk/app-debug.apk
```

请用户外放打一通电话，等 Lina 说话时不要出声，听 3 轮。然后看只读日志：

```bash
adb -s R5CY41X5AXR logcat -d | grep -E "LinaTag|VAD|speech|听到用户" | tail -80
```

**通过标准**：Lina 说话期间日志里没有「用户开口」「听到用户」这类由她自己的声音触发的事件；她能正常说完一句话。

- 不通过 → 停下，把日志结论告诉用户，调录音参数（候选：`AndroidAudioSource.mic` + `echoCancel`；关掉 `noiseSuppress`）后再验。不要往下做。
- 通过 → 告诉用户验证结果，进入 Task 2。

---

### Task 2: 播放插件加 `clear`，打断不销毁播放通道

现在每次打断都 `release()` 整个播放引擎，下次再 `setup`，推断是打断瞬间收音卡顿的原因。改成只清缓冲。清之前补 20 ms 从最后一个采样淡出到静音的过渡，避免爆音。

**Files:**
- Modify: `packages/flutter_pcm_sound/lib/flutter_pcm_sound.dart`（`release()` 之前加方法）
- Modify: `packages/flutter_pcm_sound/android/src/main/java/com/lib/flutter_pcm_sound/FlutterPcmSoundPlugin.java:199-203`
- Modify: `packages/flutter_pcm_sound/ios/Classes/FlutterPcmSoundPlugin.m:259-263`
- Modify: `lib/voice/realtime/pcm_player_sink.dart`
- Test: `test/voice/pcm_player_sink_test.dart`

**Interfaces:**
- Produces: `PcmEngine.clear()`（`Future<void>`，清空未播数据，引擎保持可用）；`PcmPlayerSink.flush()` 改为调用 `clear()`。

- [ ] **Step 1: 写失败的测试**

`test/voice/pcm_player_sink_test.dart` 的 `FakeEngine` 里，`reset` 那行后面加：

```dart
  @override
  Future<void> clear() async => log.add('clear');
```

把测试 `'audio written after flush plays and re-initialises the engine'` 整体替换为下面两个测试：

```dart
  test('flush clears the buffer and the next write plays without setup again',
      () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4));
    await settle();
    await sink.flush();
    sink.write(bytes(6));
    await settle();
    // 清空后引擎还在：不用重新 setup。bytes(4) 全是 0，没有淡出过渡。
    expect(engine.log, ['setup:24000:1', 'feed:4', 'clear', 'feed:6']);
  });

  test('flush fades the last sample to silence over 20 ms', () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    final loud = ByteData(4)..setInt16(2, -8000, Endian.little);
    sink.write(loud.buffer.asUint8List());
    await settle();
    await sink.flush();
    final fade = engine.log.indexOf('feed:960'); // 20ms × 24kHz × 2 字节
    expect(fade, greaterThan(engine.log.indexOf('clear')));
    expect(engine.fadeBytes.last[0], -8000);
    expect(engine.fadeBytes.last[479], 0);
  });
```

`FakeEngine` 的 `feed` 改成同时记下数据：

```dart
  final fadeBytes = <List<int>>[];
```

（放在 `FakeEngine` 的 `log` 字段后面）并把 `feed` 改为：

```dart
  @override
  Future<void> feed(Uint8List pcm16) async {
    final g = gate;
    if (g != null) await g.future;
    log.add('feed:${pcm16.length}');
    final data = ByteData.sublistView(pcm16);
    fadeBytes.add([
      for (var i = 0; i + 1 < pcm16.length; i += 2)
        data.getInt16(i, Endian.little),
    ]);
  }
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/voice/pcm_player_sink_test.dart`
Expected: 编译失败：`FakeEngine` 没有 `clear`（`PcmEngine` 也还没有）。

- [ ] **Step 3: 三层实现 `clear`**

Dart 插件 `packages/flutter_pcm_sound/lib/flutter_pcm_sound.dart`，在 `release()` 之前加：

```dart
  /// 丢弃所有还没播的样本；播放通道保持可用。
  static Future<void> clear() async {
    return await _invokeMethod('clear');
  }
```

Android `FlutterPcmSoundPlugin.java`，在 `case "release"` 之前加：

```java
                case "clear": {
                    // 正在写的这一小片（最多 200 帧）会照常写完，所以最多漏出约 4ms 旧音频。
                    if (mDidSetup) {
                        synchronized (mSamples) {
                            mSamples.clear();
                        }
                    }
                    result.success(true);
                    break;
                }
```

iOS `FlutterPcmSoundPlugin.m`，在 `else if([@"release" ...` 之前加：

```objc
        else if([@"clear" isEqualToString:call.method])
        {
            @synchronized (self.mSamples) {
                [self.mSamples setLength:0];
            }
            result(@YES);
        }
```

- [ ] **Step 4: `PcmEngine` 和 `PcmPlayerSink`**

`lib/voice/realtime/pcm_player_sink.dart`：`PcmEngine` 接口里 `reset()` 之后加

```dart
  /// 丢弃还没播的数据，引擎保持可用（打断用这个，不要 reset）。
  Future<void> clear();
```

`FlutterPcmEngine` 的 `reset()` 之后加

```dart
  @override
  Future<void> clear() => FlutterPcmSound.clear();
```

`PcmPlayerSink`：`_tail` 字段后加字段

```dart
  int _lastSample = 0;
```

`write()` 里 `_tail = _tail.then((_) async { ... })` 的 `await _engine.feed(pcm16);` 之前加一行：

```dart
          _lastSample = lastSampleOf(pcm16);
```

`flush()` 整体替换为：

```dart
  @override
  Future<void> flush() async {
    _generation++;
    // 只清缓冲，播放通道不重建（重建会在打断瞬间卡一下录音）。
    // 最后一个采样不为 0 时补 20ms 淡出，避免戛然而止的爆音。
    _tail = _tail.then((_) async {
      if (_setup == null) return;
      await _engine.clear();
      if (_lastSample != 0) await _engine.feed(fadeToSilence(_lastSample, sampleRate));
      _lastSample = 0;
    }).catchError((Object _) {
      _setup = null;
    });
    await _tail;
  }
```

文件末尾加两个顶层函数：

```dart
/// 缓冲里最后一个采样的值；没有完整采样时为 0。
int lastSampleOf(Uint8List pcm16) {
  if (pcm16.length < 2) return 0;
  return ByteData.sublistView(pcm16).getInt16(pcm16.length - 2, Endian.little);
}

/// 从 [from] 线性淡出到静音的 20 ms PCM16。
Uint8List fadeToSilence(int from, int sampleRate) {
  final frames = sampleRate ~/ 50;
  final out = ByteData(frames * 2);
  for (var i = 0; i < frames; i++) {
    out.setInt16(i * 2, (from * (frames - 1 - i) ~/ (frames - 1)), Endian.little);
  }
  return out.buffer.asUint8List();
}
```

`dispose()` 不变（仍然 `release()`）。

既有那个用 `gate` 卡住 `feed` 的测试原来断言 `reset`：flush 不再 release，要先放行 gate 再断言 `clear`，否则 `await sink.flush()` 会一直等在 gate 上。

- [ ] **Step 5: 运行确认通过**

Run: `flutter test test/voice/pcm_player_sink_test.dart`
Expected: PASS，6 个测试。

- [ ] **Step 6: 确认通话/训练测试没被带坏**

Run: `flutter test test/call test/coach`
Expected: 全部 PASS（数量与改前一致；有失败先看是不是别的原因，不要改 unrelated 代码）。

---

### Task 3: `realtime_socket.dart` 通道

**Files:**
- Create: `lib/voice/realtime/realtime_socket.dart`
- Modify: `lib/voice/realtime/credential_retry.dart`（补 `const realtimePingInterval = Duration(seconds: 20);`，仓库里原本没有）
- Test: `test/voice/realtime_socket_test.dart`

**Interfaces:**
- Consumes: `lib/voice/realtime/credential_retry.dart` 的 `connectWithCredentialRetry`、`isCredentialRejection`；`QwenRealtimeCredential.authorizationHeader`。
- Produces:
  - `abstract interface class RealtimeTransport { Stream<String> get messages; void send(String json); Future<void> close(); }`
  - `typedef TransportFactory = Future<RealtimeTransport> Function({required QwenRealtimeCredential credential, required String model});`
  - `typedef WebSocketDial = Future<WebSocket> Function(Uri uri, String authorization);`
  - `Future<RealtimeTransport> openQwenSocket({required QwenRealtimeCredential credential, required String model, WebSocketDial? dial})`
  - `Future<QwenRealtimeCredential> fetchRealtimeCredential({bool forceRefresh = false})`（调试 Key 优先，否则走后台）
  - `String applyRealtimeModel(String url, String model)`

- [ ] **Step 1: 写失败的测试**

`test/voice/realtime_socket_test.dart`：

```dart
import 'dart:async';
import 'dart:io';

import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/voice/realtime/realtime_socket.dart';
import 'package:flutter_test/flutter_test.dart';

/// 只为了拿到一个 WebSocket 实例；不会被真的用。
class _FakeSocket implements WebSocket {
  final closed = Completer<void>();

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closed.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('地址里的模型换成指定模型，凭证放进 Authorization 头', () async {
    final seen = <Uri>[];
    final auth = <String>[];
    final transport = await openQwenSocket(
      credential: const QwenRealtimeCredential(
        token: 'st-abc',
        websocketUrl:
            'wss://h.test/api-ws/v1/realtime?model=qwen-audio-3.1-realtime-plus',
      ),
      model: 'qwen-audio-3.1-realtime-flash',
      dial: (uri, authorization) async {
        seen.add(uri);
        auth.add(authorization);
        return _FakeSocket();
      },
    );
    expect(seen.single.host, 'h.test');
    expect(seen.single.path, '/api-ws/v1/realtime');
    expect(seen.single.queryParameters['model'], 'qwen-audio-3.1-realtime-flash');
    expect(auth.single, 'Bearer st-abc');
    await transport.close();
  });

  test('applyRealtimeModel 保留地址里的其他参数', () {
    expect(
      applyRealtimeModel('wss://h.test/api-ws/v1/realtime?model=a&x=1', 'b'),
      'wss://h.test/api-ws/v1/realtime?model=b&x=1',
    );
  });
}
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/voice/realtime_socket_test.dart`
Expected: 编译失败，`realtime_socket.dart` 不存在。

- [ ] **Step 3: 实现**

`lib/voice/realtime/realtime_socket.dart`：

```dart
import 'dart:async';
import 'dart:io';

import '../../api/business/qwen_realtime_api.dart';
import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';
import 'credential_retry.dart';

/// 与千问之间的 JSON 文本通道。抽出来是为了让协议层可以用假通道做单测。
abstract interface class RealtimeTransport {
  Stream<String> get messages;
  void send(String json);
  Future<void> close();
}

typedef TransportFactory =
    Future<RealtimeTransport> Function({
      required QwenRealtimeCredential credential,
      required String model,
    });

typedef WebSocketDial = Future<WebSocket> Function(Uri uri, String authorization);

/// 调试包备用：本机 `flutter build --dart-define=LINA_QWEN_API_KEY=<长期 Key>`。
/// 长期 Key 只在编译时注入，不进仓库、不进日志。正式包不传，走后台下发的临时 Key。
const qwenDebugApiKey = String.fromEnvironment('LINA_QWEN_API_KEY');
const qwenDefaultWsUrl =
    'wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen-audio-3.1-realtime-flash';

Future<QwenRealtimeCredential> fetchRealtimeCredential({
  bool forceRefresh = false,
}) async {
  if (qwenDebugApiKey.isNotEmpty) {
    return const QwenRealtimeCredential(
      model: 'qwen-audio-3.1-realtime-flash',
      token: qwenDebugApiKey,
      websocketUrl: qwenDefaultWsUrl,
    );
  }
  return fetchQwenRealtimeCredential(forceRefresh: forceRefresh);
}

/// 后台下发的地址带的是别的模型，换成 [model]，其余查询参数保留。
String applyRealtimeModel(String url, String model) {
  final uri = Uri.parse(url);
  return uri
      .replace(queryParameters: {...uri.queryParameters, 'model': model})
      .toString();
}

/// 用凭证建连。凭证重试（被拒强刷一次、握手 10 秒超时、迟到连接关掉）
/// 由调用方通过 [connectWithCredentialRetry] 负责，这里只管一次握手。
Future<RealtimeTransport> openQwenSocket({
  required QwenRealtimeCredential credential,
  required String model,
  WebSocketDial? dial,
}) async {
  final uri = Uri.parse(applyRealtimeModel(credential.websocketUrl, model));
  // 只记主机和模型，不记凭证。
  linaLog('net', '连接语音服务 ${uri.host} model=$model');
  final socket = await (dial ?? _dial)(uri, credential.authorizationHeader);
  socket.pingInterval = realtimePingInterval;
  return _SocketTransport(socket);
}

Future<WebSocket> _dial(Uri uri, String authorization) =>
    WebSocket.connect(uri.toString(), headers: {'Authorization': authorization});

class _SocketTransport implements RealtimeTransport {
  _SocketTransport(this._socket);

  final WebSocket _socket;

  @override
  Stream<String> get messages => _socket.where((e) => e is String).cast<String>();

  @override
  void send(String json) => _socket.add(json);

  @override
  Future<void> close() => _socket.close();
}
```

- [ ] **Step 4: 运行确认通过**

Run: `flutter test test/voice/realtime_socket_test.dart`
Expected: PASS，2 个测试。

---

### Task 4: `realtime_session.dart` 协议层

只做三件事：建会话、上行（音频切片 / 建条目 / 触发 / 取消）、下行（JSON 解析成类型化事件）。不含业务逻辑。

**Files:**
- Create: `lib/voice/realtime/realtime_session.dart`
- Create: `test/voice/fake_transport.dart`（桥接、对话页、通话测试共用的假通道）
- Test: `test/voice/realtime_session_test.dart`

**Interfaces:**
- Consumes: Task 3 的 `RealtimeTransport`。
- Produces:
  - 类型化事件（`sealed class RealtimeEvent`）：`SpeechStarted()`、`SpeechStopped(String? reason)`、`UserHeard(String text)`、`AmbientTranscript(String text)`、`ResponseCreated(String responseId)`、`CoachTextDelta(String responseId, String text)`、`CoachTextDone(String responseId, String text)`、`CoachAudioDelta(String responseId, Uint8List pcm)`、`FunctionCallRequested(String callId, String name, Map<String, Object?> arguments)`、`ResponseFinished(String responseId, String status)`、`ServerError(String type, String code, String message)`、`UnknownEvent(String type)`
  - `RealtimeEvent parseRealtimeEvent(String raw)`
  - `class RealtimeSession`：
    - `RealtimeSession({required RealtimeTransport transport, String logArea = 'train', List<Map<String, Object?>>? history})`（`history` 由调用方持有并传入，重建会话后历史不丢）
    - `Stream<RealtimeEvent> get events`
    - `Future<void> get closed`（意外断开时完成；自己 `close()` 不触发）
    - `Future<void> configure({required String instructions, List<Map<String, Object?>> tools = const [], required Map<String, Object?>? turnDetection, String? voice})`
    - `Future<void> updateInstructions(String instructions, {Duration timeout = const Duration(seconds: 3)})`（服务端回 error 时抛错）
    - `void appendAudio(Uint8List pcm16)`、`void flushAudio()`、`void commitAudio()`
    - `void responseCreate({int? maxOutputTokens})`、`void responseCancel()`
    - `void createItem({String type = 'message', String role = 'user', String? text, String? callId, Map<String, Object?>? output})`
    - `void recordAssistant(String text)`、`void replay()`
    - `List<Map<String, Object?>> history`
    - `Future<void> close()`

- [ ] **Step 1: 写假通道（测试公共件）**

`test/voice/fake_transport.dart`：

```dart
import 'dart:async';
import 'dart:convert';

import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/voice/realtime/realtime_socket.dart';

Future<QwenRealtimeCredential> stubCredential({bool forceRefresh = false}) =>
    Future.value(
      const QwenRealtimeCredential(
        token: 'st-test',
        websocketUrl: 'wss://h.test/api-ws/v1/realtime?model=plus',
      ),
    );

/// 像真服务端一样回应客户端事件的假通道。
class FakeTransport implements RealtimeTransport {
  FakeTransport({this.autoReply = true}) {
    // 真服务端建连后立刻发 session.created：等有人监听再发，免得早一步丢了。
    controller.onListen = () {
      scheduleMicrotask(() => emit('session.created', {'session': {'id': 's1'}}));
    };
  }

  final controller = StreamController<String>.broadcast(sync: true);
  bool _firing = false;
  final sent = <Map<String, Object?>>[];
  bool closed = false;

  /// 收到客户端事件后自动回服务端事件（session.updated / item.created）。
  final bool autoReply;

  /// 设了它，下一个 session.update 回这个 error 事件，不回 session.updated。
  Map<String, Object?>? sessionError;

  /// 设了它，下一个 response.create 回这个 error 事件。
  Map<String, Object?>? responseError;

  var _seq = 0;

  @override
  Stream<String> get messages => controller.stream;

  @override
  void send(String json) {
    final msg = Map<String, Object?>.from(jsonDecode(json) as Map);
    sent.add(msg);
    if (!autoReply) return;
    switch (msg['type']) {
      case 'session.update':
        final err = sessionError;
        if (err != null) {
          sessionError = null;
          emit('error', {'error': err});
        } else {
          emit('session.updated', {'session': msg['session']});
        }
      case 'conversation.item.create':
        emit('conversation.item.created', {'item': msg['item']});
      case 'response.create':
        final err = responseError;
        if (err != null) {
          responseError = null;
          emit('error', {'error': err});
        }
    }
  }

  @override
  Future<void> close() async {
    closed = true;
    await controller.close();
  }

  /// 发一条服务端事件。[fields] 直接并进顶层 JSON。
  void emit(String type, [Map<String, Object?> fields = const {}]) {
    if (controller.isClosed) return;
    final raw = jsonEncode({'event_id': 'e${_seq++}', 'type': type, ...fields});
    // 同步广播流不能嵌套派发（客户端处理事件时又发消息），重入时挪到微任务。
    if (_firing) {
      scheduleMicrotask(() => _deliver(raw));
      return;
    }
    _deliver(raw);
  }

  void _deliver(String raw) {
    if (controller.isClosed) return;
    _firing = true;
    controller.add(raw);
    _firing = false;
  }

  List<Map<String, Object?>> sentOf(String type) => [
    for (final m in sent)
      if (m['type'] == type) m,
  ];

  /// 模拟服务端：开始一条回复，给一句字幕，结束。
  void replyText(String text, {String responseId = 'r1', String status = 'completed'}) {
    emit('response.created', {'response': {'id': responseId}});
    emit('response.output_item.added', {
      'response_id': responseId,
      'output_index': 0,
      'item': {'type': 'message', 'role': 'assistant'},
    });
    emit('response.audio_transcript.done', {'response_id': responseId, 'transcript': text});
    emit('response.done', {'response': {'id': responseId, 'status': status}});
  }

  /// 模拟服务端：开始一条回复，给字幕和音频，结束。
  void replyAudio(String text, List<int> pcm, {String responseId = 'r1'}) {
    emit('response.created', {'response': {'id': responseId}});
    emit('response.audio_transcript.done', {'response_id': responseId, 'transcript': text});
    emit('response.audio.delta', {
      'response_id': responseId,
      'delta': base64Encode(pcm),
    });
    emit('response.done', {'response': {'id': responseId, 'status': 'completed'}});
  }

  /// 连接断掉（服务端关连接、网络断）。
  void drop() {
    if (!controller.isClosed) controller.close();
  }
}
```

- [ ] **Step 2: 写失败的测试**

`test/voice/realtime_session_test.dart`：

```dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/realtime/realtime_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

RealtimeSession sessionOf(FakeTransport t) =>
    RealtimeSession(transport: t, logArea: 'test');

Uint8List audio(int n) => Uint8List(n);

void main() {
  group('事件解析', () {
    RealtimeEvent parse(Map<String, Object?> fields) =>
        parseRealtimeEvent(jsonEncode(fields));

    test('每种服务端事件解析成对应的类型化事件', () {
      expect(parse({'type': 'input_audio_buffer.speech_started'}), isA<SpeechStarted>());
      expect(
        parse({'type': 'input_audio_buffer.speech_stopped', 'reason': 'turn_invalid'}),
        isA<SpeechStopped>().having((e) => e.reason, 'reason', 'turn_invalid'),
      );
      expect(
        parse({'type': 'conversation.item.input_audio_transcription.completed', 'transcript': ' 今天练什么 '}),
        isA<UserHeard>().having((e) => e.text, 'text', '今天练什么'),
      );
      expect(
        parse({'type': 'conversation.item.ambient_audio_transcription.delta', 'text': '嗯'}),
        isA<AmbientTranscript>().having((e) => e.text, 'text', '嗯'),
      );
      expect(
        parse({'type': 'response.created', 'response': {'id': 'r9'}}),
        isA<ResponseCreated>().having((e) => e.responseId, 'id', 'r9'),
      );
      expect(
        parse({'type': 'response.audio_transcript.delta', 'response_id': 'r9', 'delta': '你好'}),
        isA<CoachTextDelta>().having((e) => e.text, 'text', '你好'),
      );
      expect(
        parse({'type': 'response.audio_transcript.done', 'response_id': 'r9', 'transcript': '你好。'}),
        isA<CoachTextDone>().having((e) => e.text, 'text', '你好。'),
      );
      expect(
        parse({'type': 'response.audio.delta', 'response_id': 'r9', 'delta': base64Encode([1, 2, 3])}),
        isA<CoachAudioDelta>().having((e) => e.pcm, 'pcm', [1, 2, 3]),
      );
      expect(
        parse({
          'type': 'response.output_item.done',
          'response_id': 'r9',
          'item': {
            'type': 'function_call',
            'call_id': 'call_1',
            'name': 'start_set',
            'arguments': '{"reps":12}',
          },
        }),
        isA<FunctionCallRequested>()
            .having((e) => e.callId, 'callId', 'call_1')
            .having((e) => e.name, 'name', 'start_set')
            .having((e) => e.arguments, 'args', {'reps': 12}),
      );
      expect(
        parse({'type': 'response.done', 'response': {'id': 'r9', 'status': 'cancelled'}}),
        isA<ResponseFinished>()
            .having((e) => e.responseId, 'id', 'r9')
            .having((e) => e.status, 'status', 'cancelled'),
      );
      expect(
        parse({
          'type': 'error',
          'error': {'type': 'invalid_request_error', 'code': 'response_in_progress', 'message': 'Cannot create response while another response is in progress.'},
        }),
        isA<ServerError>()
            .having((e) => e.type, 'type', 'invalid_request_error')
            .having((e) => e.code, 'code', 'response_in_progress')
            .having((e) => e.message, 'message', contains('Cannot create')),
      );
    });

    test('未知类型和坏 JSON 不抛异常，归为 unknown', () {
      expect(parse({'type': 'rate_limits.updated'}), isA<UnknownEvent>());
      expect(parseRealtimeEvent('not json'), isA<UnknownEvent>());
      expect(
        parse({'type': 'response.output_item.done', 'item': {'type': 'message'}}),
        isA<UnknownEvent>(),
      );
    });
  });

  group('建会话', () {
    test('session.update：音频+文字、中文转写、指令、工具、轮次模式；等到 session.updated', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      var ready = false;
      final configuring = s
          .configure(
            instructions: '你是教练',
            tools: [
              {
                'type': 'function',
                'function': {'name': 'start_set', 'description': 'd', 'parameters': {'type': 'object'}},
              },
            ],
            turnDetection: const {'type': 'smart_turn_v2'},
            voice: 'longanqian_v3.1',
          )
          .then((_) => ready = true);
      await Future<void>.delayed(Duration.zero);
      expect(ready, isFalse, reason: '还没收到 session.updated');
      t.emit('session.updated', {'session': {}});
      await configuring;
      expect(ready, isTrue);

      final msg = t.sentOf('session.update').single;
      final session = msg['session'] as Map;
      expect(session['modalities'], ['audio', 'text']);
      expect(session['input_audio_format'], 'pcm');
      expect(session['output_audio_format'], 'pcm');
      expect(session['instructions'], '你是教练');
      expect(session['input_audio_transcription'], {'language': 'zh'});
      expect(session['turn_detection'], {'type': 'smart_turn_v2'});
      expect(session['voice'], 'longanqian_v3.1');
      expect(session['tools'], [
        {
          'type': 'function',
          'function': {'name': 'start_set', 'description': 'd', 'parameters': {'type': 'object'}},
        },
      ]);
      await s.close();
    });

    test('不指定音色时不带 voice；按住说话用 turn_detection = null', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      final raw = jsonEncode(t.sentOf('session.update').single);
      expect(raw, contains('"turn_detection":null'));
      expect(raw, isNot(contains('"voice"')));
      await s.close();
    });

    test('建会话时服务端报错：configure 抛错', () async {
      final t = FakeTransport()
        ..sessionError = {
          'type': 'invalid_request_error',
          'code': 'invalid_voice',
          'message': 'voice not found',
        };
      final s = sessionOf(t);
      await expectLater(
        s.configure(instructions: 'p', turnDetection: null, voice: 'nope'),
        throwsA(isA<StateError>()),
      );
      await s.close();
    });
  });

  group('上行', () {
    test('音频按 40ms（1280 字节）切片上传，零头留在缓冲里', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.appendAudio(audio(3000)); // 2 帧整 + 440 零头
      s.appendAudio(audio(1000)); // 零头凑成 1440：再 1 帧 + 160
      var appends = t.sentOf('input_audio_buffer.append');
      expect(appends.map((m) => base64Decode(m['audio'] as String).length), [1280, 1280, 1280]);
      s.flushAudio();
      appends = t.sentOf('input_audio_buffer.append');
      expect(base64Decode(appends.last['audio'] as String).length, 160);
      await s.close();
    });

    test('commit：先补发零头，再发 input_audio_buffer.commit', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.appendAudio(audio(100));
      s.commitAudio();
      final types = t.sent.skip(1).map((m) => m['type']).toList();
      expect(types, ['input_audio_buffer.append', 'input_audio_buffer.commit']);
      await s.close();
    });

    test('触发与取消', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.responseCreate(maxOutputTokens: 40);
      s.responseCreate();
      s.responseCancel();
      expect(t.sentOf('response.create').map((m) => m['response']), [
        {'max_output_tokens': 40},
        null,
      ]);
      expect(t.sentOf('response.cancel'), hasLength(1));
      await s.close();
    });

    test('文字条目与工具结果', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.createItem(role: 'user', text: '今天练什么');
      s.createItem(role: 'system', text: '用户打断了你');
      s.createItem(role: 'assistant', text: '我们练深蹲');
      s.createItem(type: 'function_call_output', callId: 'call_1', output: {'ok': true});
      final items = t.sentOf('conversation.item.create').map((m) => m['item']).toList();
      expect(items, [
        {
          'type': 'message',
          'role': 'user',
          'content': [
            {'type': 'input_text', 'text': '今天练什么'},
          ],
        },
        {
          'type': 'message',
          'role': 'system',
          'content': [
            {'type': 'input_text', 'text': '用户打断了你'},
          ],
        },
        {
          'type': 'message',
          'role': 'assistant',
          'content': [
            {'type': 'output_text', 'text': '我们练深蹲'},
          ],
        },
        {'type': 'function_call_output', 'call_id': 'call_1', 'output': '{"ok":true}'},
      ]);
      await s.close();
    });
  });

  group('对话历史', () {
    test('记下用户转写、教练回复和写入的文字条目；回放时按顺序重发', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      t.emit('conversation.item.input_audio_transcription.completed', {'transcript': '练背'});
      s.recordAssistant('好，练背。');
      s.createItem(role: 'user', text: '第 3 次');
      expect(s.history.map((i) => [i['role'], (i['content'] as List).first['text']]), [
        ['user', '练背'],
        ['assistant', '好，练背。'],
        ['user', '第 3 次'],
      ]);
      t.sent.clear();
      s.replay();
      expect(t.sentOf('conversation.item.create').map((m) => m['item']), s.history);
      await s.close();
    });

    test('最多留 20 条（约 10 轮）', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      for (var i = 0; i < 25; i++) {
        s.createItem(role: 'user', text: '$i');
      }
      expect(s.history, hasLength(20));
      expect((s.history.first['content'] as List).first['text'], '5');
      await s.close();
    });
  });

  group('指令热更新与断开', () {
    test('updateInstructions 等到 session.updated 才返回', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      final configuring = s.configure(instructions: 'p', turnDetection: null);
      await Future<void>.delayed(Duration.zero);
      t.emit('session.updated', {'session': {}});
      await configuring;
      var done = false;
      final updating = s.updateInstructions('新指令').then((_) => done = true);
      await Future<void>.delayed(Duration.zero);
      expect(done, isFalse);
      t.emit('session.updated', {'session': {}});
      await updating;
      expect(t.sentOf('session.update').last['session'], {'instructions': '新指令'});
      await s.close();
    });

    test('服务端拒绝热更新时抛错', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      t.sessionError = {'type': 'invalid_request_error', 'message': 'not allowed'};
      await expectLater(s.updateInstructions('新指令'), throwsA(isA<StateError>()));
      await s.close();
    });

    test('回复生成中的报错不算热更新被拒', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      final configuring = s.configure(instructions: 'p', turnDetection: null);
      await Future<void>.delayed(Duration.zero);
      t.emit('session.updated', {'session': {}});
      await configuring;
      t.emit('response.created', {'response': {'id': 'r1'}});
      final updating = s.updateInstructions('新指令');
      await Future<void>.delayed(Duration.zero);
      t.emit('error', {
        'error': {'type': 'invalid_request_error', 'message': 'response in progress'},
      });
      await Future<void>.delayed(Duration.zero);
      t.emit('session.updated', {'session': {}});
      await updating;
      await s.close();
    });

    test('连接断开：closed 完成；自己 close 不触发', () async {
      final dropped = FakeTransport();
      final a = sessionOf(dropped);
      var closed = false;
      a.closed.then((_) => closed = true);
      dropped.drop();
      await Future<void>.delayed(Duration.zero);
      expect(closed, isTrue);

      final kept = FakeTransport();
      final b = sessionOf(kept);
      var bClosed = false;
      b.closed.then((_) => bClosed = true);
      await b.close();
      await Future<void>.delayed(Duration.zero);
      expect(bClosed, isFalse);
      expect(kept.closed, isTrue);
    });
  });
}
```

- [ ] **Step 3: 运行确认失败**

Run: `flutter test test/voice/realtime_session_test.dart`
Expected: 编译失败，`realtime_session.dart` 不存在。

- [ ] **Step 4: 实现协议层**

`lib/voice/realtime/realtime_session.dart`：

```dart
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../utils/lina_log.dart';
import 'realtime_socket.dart';

/// 等服务端建会话 / 确认更新的最长时间。
const realtimeSessionTimeout = Duration(seconds: 10);

/// 每帧 40ms：16000Hz × 2 字节 × 0.04s。
const audioFrameBytes = 1280;

/// 回放用：最近这些条用户/教练文本（约 10 轮）。
const historyLimit = 20;

sealed class RealtimeEvent {
  const RealtimeEvent();
}

/// 用户开口。服务端判定的人声起点，会自己取消正在生成的回复。
class SpeechStarted extends RealtimeEvent {
  const SpeechStarted();
}

/// 用户停下。`reason = turn_invalid` 表示这轮被判为无意义，不会触发回复。
class SpeechStopped extends RealtimeEvent {
  const SpeechStopped(this.reason);
  final String? reason;
}

/// 用户这句话的完整转写。
class UserHeard extends RealtimeEvent {
  const UserHeard(this.text);
  final String text;
}

/// 无意义声音（“嗯”“啊”）的转写，不触发回复。
class AmbientTranscript extends RealtimeEvent {
  const AmbientTranscript(this.text);
  final String text;
}

class ResponseCreated extends RealtimeEvent {
  const ResponseCreated(this.responseId);
  final String responseId;
}

class CoachTextDelta extends RealtimeEvent {
  const CoachTextDelta(this.responseId, this.text);
  final String responseId;
  final String text;
}

class CoachTextDone extends RealtimeEvent {
  const CoachTextDone(this.responseId, this.text);
  final String responseId;
  final String text;
}

class CoachAudioDelta extends RealtimeEvent {
  const CoachAudioDelta(this.responseId, this.pcm);
  final String responseId;
  final Uint8List pcm;
}

class FunctionCallRequested extends RealtimeEvent {
  const FunctionCallRequested(this.callId, this.name, this.arguments);
  final String callId;
  final String name;
  final Map<String, Object?> arguments;
}

/// 回复结束。`status` 正常是 `completed`，被打断是 `cancelled`。
class ResponseFinished extends RealtimeEvent {
  const ResponseFinished(this.responseId, this.status);
  final String responseId;
  final String status;
}

class ServerError extends RealtimeEvent {
  const ServerError(this.type, this.code, this.message);
  final String type;
  final String code;
  final String message;
}

class UnknownEvent extends RealtimeEvent {
  const UnknownEvent(this.type);
  final String type;
}

RealtimeEvent parseRealtimeEvent(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const UnknownEvent('bad json');
  }
  if (decoded is! Map) return const UnknownEvent('non-map');
  return parseRealtimeMap(Map<String, Object?>.from(decoded));
}

RealtimeEvent parseRealtimeMap(Map<String, Object?> json) {
  final type = json['type'] as String? ?? '';
  final response = json['response'];
  // response.created / done 把 id 放在 response 里，其余事件放在顶层 response_id。
  final rid =
      json['response_id'] as String? ??
      (response is Map ? (response['id'] as String? ?? '') : '');
  switch (type) {
    case 'input_audio_buffer.speech_started':
      return const SpeechStarted();
    case 'input_audio_buffer.speech_stopped':
      return SpeechStopped(json['reason'] as String?);
    case 'conversation.item.input_audio_transcription.completed':
      return UserHeard(_text(json['transcript']));
    case 'conversation.item.ambient_audio_transcription.completed':
      return AmbientTranscript(_text(json['transcript']));
    case 'conversation.item.ambient_audio_transcription.delta':
      // 增量不 trim，理由同下面的教练字幕增量。
      return AmbientTranscript(json['text'] as String? ?? '');
    case 'response.created':
      return ResponseCreated(rid);
    case 'response.audio_transcript.delta':
      // 增量不 trim：片间的空格是词的一部分，拼起来才对。
      return CoachTextDelta(rid, json['delta'] as String? ?? '');
    case 'response.audio_transcript.done':
      return CoachTextDone(rid, _text(json['transcript']));
    case 'response.audio.delta':
      final b64 = _text(json['delta']);
      return CoachAudioDelta(rid, b64.isEmpty ? Uint8List(0) : base64Decode(b64));
    case 'response.output_item.done':
      final item = json['item'];
      if (item is Map && item['type'] == 'function_call') {
        return FunctionCallRequested(
          item['call_id'] as String? ?? '',
          item['name'] as String? ?? '',
          _arguments(item['arguments']),
        );
      }
      return UnknownEvent('$type:${item is Map ? item['type'] : ''}');
    case 'response.done':
      return ResponseFinished(
        rid,
        response is Map ? (response['status'] as String? ?? '') : '',
      );
    case 'error':
      final error = json['error'];
      if (error is! Map) return const ServerError('', '', '');
      return ServerError(
        error['type'] as String? ?? '',
        error['code']?.toString() ?? '',
        error['message'] as String? ?? '',
      );
    default:
      return UnknownEvent(type);
  }
}

String _text(Object? value) => value?.toString().trim() ?? '';

Map<String, Object?> _arguments(Object? raw) {
  if (raw is Map) return Map<String, Object?>.from(raw);
  if (raw is String && raw.isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } on FormatException {
      // 不是 JSON：当成空参数，让上层照常回一个失败结果。
    }
  }
  return const {};
}

class RealtimeSession {
  RealtimeSession({
    required this.transport,
    this.logArea = 'train',
    List<Map<String, Object?>>? history,
  }) : history = history ?? <Map<String, Object?>>[] {
    _sub = transport.messages.listen(
      _onMessage,
      onError: (Object _) => _linkClosed(),
      onDone: _linkClosed,
    );
  }

  final RealtimeTransport transport;
  final String logArea;
  final _events = StreamController<RealtimeEvent>.broadcast(sync: true);
  final _link = Completer<void>();
  late final StreamSubscription<String> _sub;
  final _buffer = BytesBuilder(copy: false);
  Completer<void>? _created;
  Completer<void>? _updated;
  bool _sessionCreated = false;
  bool _responseActive = false;

  /// 最近 10 轮对话文本（conversation.item.create 里的 item），重连和 rollover 时回放。
  /// 由桥接层持有并传进来，这样重建会话后历史还在。
  final List<Map<String, Object?>> history;

  Stream<RealtimeEvent> get events => _events.stream;

  /// 连接断开时完成。自己 [close] 时不会触发。
  Future<void> get closed => _link.future;

  void _linkClosed() {
    if (!_link.isCompleted) _link.complete();
  }

  void _onMessage(String raw) {
    final event = parseRealtimeEvent(raw);
    switch (event) {
      case UnknownEvent(type: 'session.created'):
        _sessionCreated = true;
        _created?.complete();
      case UnknownEvent(type: 'session.updated'):
        _updated?.complete();
      case ResponseCreated():
        _responseActive = true;
      case ResponseFinished():
        _responseActive = false;
      case ServerError(:final type, :final message):
        linaLog(logArea, '服务端报错：$type $message');
        final updated = _updated;
        // 回复生成中的报错（如 response_in_progress）来自 response.create，
        // 不是热更新被拒；误判会让桥白重建一次会话。
        if (!_responseActive && updated != null && !updated.isCompleted) {
          updated.completeError(StateError(message));
        }
      case UserHeard(text: final text) when text.isNotEmpty:
        _remember(_textItem('user', text));
      case UnknownEvent(:final type):
        linaLog(logArea, '未识别的服务端事件：$type');
      default:
        break;
    }
    if (!_events.isClosed) _events.add(event);
  }

  /// 建会话：收到 session.created 后发 session.update，等到 session.updated 才算就绪。
  /// 服务端报错或超时都会抛错。
  Future<void> configure({
    required String instructions,
    List<Map<String, Object?>> tools = const [],
    required Map<String, Object?>? turnDetection,
    String? voice,
  }) async {
    final created = Completer<void>();
    final updated = Completer<void>();
    _created = created;
    _updated = updated;
    try {
      if (!_sessionCreated) await created.future.timeout(realtimeSessionTimeout);
      _send({
        'type': 'session.update',
        'session': {
          'modalities': ['audio', 'text'],
          'input_audio_format': 'pcm',
          'output_audio_format': 'pcm',
          'instructions': instructions,
          'tools': tools,
          // 转写语言定成中文，免得被识别成别的语言。
          'input_audio_transcription': {'language': 'zh'},
          'turn_detection': turnDetection,
          if (voice != null && voice.isNotEmpty) 'voice': voice,
        },
      });
      await updated.future.timeout(realtimeSessionTimeout);
    } finally {
      _created = null;
      _updated = null;
    }
  }

  /// 运行中改指令。服务端拒绝时抛错，调用方改走重建会话。
  Future<void> updateInstructions(
    String instructions, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final updated = Completer<void>();
    _updated = updated;
    _send({
      'type': 'session.update',
      'session': {'instructions': instructions},
    });
    try {
      await updated.future.timeout(timeout);
    } finally {
      _updated = null;
    }
  }

  /// 上传麦克风 PCM16 16kHz 单声道：按 40ms 一帧切片，零头留在缓冲里。
  void appendAudio(Uint8List pcm16) {
    _buffer.add(pcm16);
    while (_buffer.length >= audioFrameBytes) {
      final pending = _buffer.takeBytes();
      _sendAudio(Uint8List.sublistView(pending, 0, audioFrameBytes));
      _buffer.add(Uint8List.sublistView(pending, audioFrameBytes));
    }
  }

  /// 把缓冲里的零头发出去（按住说话、说完一段后用）。
  void flushAudio() {
    if (_buffer.isEmpty) return;
    _sendAudio(_buffer.takeBytes());
  }

  /// 手动提交一段录音（按住说话；自动轮次模式下服务端会忽略）。
  void commitAudio() {
    flushAudio();
    _send({'type': 'input_audio_buffer.commit'});
  }

  void responseCreate({int? maxOutputTokens}) => _send({
    'type': 'response.create',
    if (maxOutputTokens != null) 'response': {'max_output_tokens': maxOutputTokens},
  });

  void responseCancel() => _send({'type': 'response.cancel'});

  /// 写一条对话条目：文字消息（user / assistant / system）或工具结果。
  /// 文字消息会进对话历史，重连时回放。
  void createItem({
    String type = 'message',
    String role = 'user',
    String? text,
    String? callId,
    Map<String, Object?>? output,
  }) {
    if (type == 'function_call_output') {
      _send({
        'type': 'conversation.item.create',
        'item': {
          'type': type,
          'call_id': callId,
          'output': jsonEncode(output ?? const {}),
        },
      });
      return;
    }
    final item = _textItem(role, text ?? '');
    _send({'type': 'conversation.item.create', 'item': item});
    _remember(item);
  }

  void recordAssistant(String text) => _remember(_textItem('assistant', text));

  void replay() {
    for (final item in history) {
      _send({'type': 'conversation.item.create', 'item': item});
    }
  }

  Future<void> close() async {
    await _sub.cancel();
    await transport.close();
    await _events.close();
  }

  void _remember(Map<String, Object?> item) {
    final text = ((item['content'] as List).first as Map)['text'];
    if (text.toString().trim().isEmpty) return;
    history.add(item);
    if (history.length > historyLimit) history.removeAt(0);
  }

  static Map<String, Object?> _textItem(String role, String text) => {
    'type': 'message',
    'role': role,
    'content': [
      {'type': role == 'assistant' ? 'output_text' : 'input_text', 'text': text},
    ],
  };

  void _send(Map<String, Object?> message) => transport.send(jsonEncode(message));

  void _sendAudio(Uint8List frame) => _send({
    'type': 'input_audio_buffer.append',
    'audio': base64Encode(frame),
  });
}
```

用户转写（`UserHeard`）来自服务端，条目本来就在服务端的历史里；但重连后是一个全新会话，所以上面 `_onMessage` 里把它也记进本地历史，回放时才带上。

- [ ] **Step 5: 运行确认通过**

Run: `flutter test test/voice/realtime_session_test.dart`
Expected: PASS，15 个测试。

---

### Task 5: 「用户只听到哪」与提示词规则

**Files:**
- Create: `lib/voice/realtime/heard_up_to.dart`
- Modify: `lib/coach/coach_prompts.dart:171`
- Test: `test/voice/heard_up_to_test.dart`

**Interfaces:**
- Produces: `String heardUpTo(String text, double playedFraction)`；`String interruptedNotice(String heard)`。

- [ ] **Step 1: 写失败的测试**

`test/voice/heard_up_to_test.dart`：

```dart
import 'package:flutter_lina/voice/realtime/heard_up_to.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('heardUpTo', () {
    test('按已播放比例截断，退到最后一个句末标点', () {
      expect(heardUpTo('好的，我们开始。先做第一组。然后休息。', 0.5), '好的，我们开始');
    });

    test('没有句末标点时退到逗号，不带标点', () {
      expect(heardUpTo('那我们，换个动作试试看', 0.6), '那我们');
    });

    test('还没听到一个完整分句：返回空', () {
      expect(heardUpTo('我们先调整一下', 0.3), '');
      expect(heardUpTo('你好。', 0), '');
      expect(heardUpTo('你好。', double.nan), '');
      expect(heardUpTo('', 0.5), '');
    });

    test('全部播完：到最后一句', () {
      expect(heardUpTo('好的。开始。', 1.0), '好的。开始');
    });

    test('全部播完但末尾没有句读：整段都听到了', () {
      expect(heardUpTo('好的。开始', 1.0), '好的。开始');
      expect(heardUpTo('那我们，换个动作试试看', 1.0), '那我们，换个动作试试看');
    });
  });

  test('interruptedNotice 带上用户听到的部分和不复述的要求', () {
    final notice = interruptedNotice('好的，我们开始');
    expect(notice, contains('「好的，我们开始」'));
    expect(notice, contains('不要复述'));
  });
}
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/voice/heard_up_to_test.dart`
Expected: 编译失败，文件不存在。

- [ ] **Step 3: 实现**

`lib/voice/realtime/heard_up_to.dart`：

```dart
/// 用户实际听到的部分：按已播比例截到最后一个句读；全播完则只去掉末尾标点。
String heardUpTo(String text, double playedFraction) {
  if (text.isEmpty || !playedFraction.isFinite || playedFraction <= 0) return '';
  // 全播完时整段都听到了，不能因为末尾没有句读就报成「没听到」。
  if (playedFraction >= 1) {
    return text.replaceFirst(RegExp(r'[。！？；!?;，,、]+$'), '');
  }
  final cut = (text.length * playedFraction.clamp(0.0, 1.0)).floor();
  final head = text.substring(0, cut);
  final sentence = head.lastIndexOf(RegExp(r'[。！？；!?;]'));
  if (sentence > 0) return head.substring(0, sentence);
  final clause = head.lastIndexOf(RegExp(r'[，,、]'));
  if (clause > 0) return head.substring(0, clause);
  return '';
}

/// 用户打断后写进会话的系统消息：告诉模型他只听到哪里，不要复述。
String interruptedNotice(String heard) =>
    '用户刚打断了你，他只听到你说到「$heard」为止，后面的没有听到。'
    '不要复述已经说过的内容；先回应用户这句，再决定要不要补说没说的部分。';
```

- [ ] **Step 4: 运行确认通过**

Run: `flutter test test/voice/heard_up_to_test.dart`
Expected: PASS，6 个测试。

- [ ] **Step 5: 提示词加规则**

`lib/coach/coach_prompts.dart` 第 171 行

```dart
- 被打断后，优先处理用户新意图，再决定是否回到原指导。
```

改成

```dart
- 被用户打断后不复述已经说过的内容：先回应用户刚说的话，再决定要不要补说没说完的部分。
```

Run: `grep -rn "打断后" lib test`
Expected: 只剩 `lib/coach/coach_prompts.dart` 的新那一行（「被用户打断后…」）；如果哪个测试断言了旧措辞，把断言改成新措辞。

Run: `flutter test test/coach/coach_prompts_test.dart test/coach/persona_consistency_test.dart`
Expected: PASS。

---

### Task 6: `QwenRealtimeBridge` 会话桥

实现现有 `RealtimeBridge`，替换 `NuiRealtimeBridge`。从旧文件原样保留：发声槽与优先级（`voice_slot.dart`）、观察过期作废、补发回复（`_queueReply` / `_flushPendingReply`）、泄露拦截与补发一次、延迟记录、静音。换掉的：SDK 网关 → `RealtimeSession`；本地 VAD / AEC 参考定时器全部删除；App 主动打断时回复在生成中就发 `response.cancel`；用户插话时写一条「只听到哪」的系统消息；断线自动重连一次并回放历史。

**Files:**
- Create: `lib/voice/realtime/qwen_realtime_bridge.dart`
- Modify: `lib/voice/realtime/realtime_bridge.dart`（公共常量）
- Test: `test/voice/qwen_realtime_bridge_test.dart`

**Interfaces:**
- Consumes: Task 3 `TransportFactory`、`openQwenSocket`、`fetchRealtimeCredential`；Task 4 `RealtimeSession` 与 `RealtimeEvent`；Task 5 `heardUpTo`、`interruptedNotice`。
- Produces:
  - `class QwenRealtimeBridge implements RealtimeBridge`，构造参数：`required AudioSink audioSink`、`TransportFactory? transportFactory`、`Future<QwenRealtimeCredential> Function({bool forceRefresh})? credentialFetch`、`String model = defaultRealtimeModel`、`String voice = coachVoiceDefault`、`Duration cancelWait = const Duration(milliseconds: 1500)`、`String logArea = 'train'`、`LeakDetector? leakDetector`、`LatencyLog? latencyLog`、`int Function()? nowMs`；成员 `void setOutputMuted(bool)`、`static List<Map<String, Object?>> toRealtimeTools(List<ToolDef>)`
  - `realtime_bridge.dart` 新增顶层常量：`const defaultRealtimeModel = 'qwen-audio-3.1-realtime-flash'`、`const coachVoiceDefault = String.fromEnvironment('LINA_COACH_VOICE')`；`nuiSessionStartTimeout` 从公共接口移出，平移到仍在用它的旧 NUI 文件里（Task 10 随旧文件一起移出），这样旧测试还能编译。
  - `String stripStageCues(String)` 随文件迁到这里。

- [ ] **Step 1: 写假通道工厂（补到测试公共件）**

`test/voice/fake_transport.dart` 末尾加：

```dart
/// 始终返回同一个假通道的工厂（只建一次连接的测试用）。
TransportFactory transportFor(FakeTransport t) =>
    ({required credential, required model}) async => t;

/// 两个假通道轮流用的工厂：第一个关了就换第二个（重连、rollover 的测试用）。
TransportFactory transportChain(FakeTransport first, FakeTransport second) =>
    ({required credential, required model}) async =>
        first.closed ? second : first;
```

- [ ] **Step 2: 写失败的测试**

`test/voice/qwen_realtime_bridge_test.dart`：

```dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/leak_detector.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

class FakeSink implements AudioSink {
  int written = 0;
  int flushed = 0;

  @override
  void write(Uint8List pcm16) => written++;

  @override
  Future<void> flush() async => flushed++;
}

/// 480 字节 = 24kHz 16bit 单声道的 10 毫秒。
Uint8List frame() => Uint8List(480);

/// 500ms 的音频。
Uint8List halfSecond() => Uint8List(24000);

Future<void> pump() => Future<void>.delayed(Duration.zero);

Future<void> waitMs(int ms) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Map<String, Object?> audioDelta(Uint8List pcm, {String rid = 'r1'}) => {
  'response_id': rid,
  'delta': base64Encode(pcm),
};

const replyDone = {'response': {'id': 'r1', 'status': 'completed'}};
const replyCancelled = {'response': {'id': 'r1', 'status': 'cancelled'}};

List<Map<String, Object?>> systemNotes(FakeTransport t) => [
  for (final m in t.sentOf('conversation.item.create'))
    if ((m['item'] as Map)['role'] == 'system') m['item'] as Map<String, Object?>,
];

void main() {
  late FakeTransport transport;
  late FakeSink sink;
  late QwenRealtimeBridge bridge;
  late List<BridgeEvent> events;
  late int clock;

  setUp(() async {
    transport = FakeTransport();
    sink = FakeSink();
    clock = 0;
    bridge = QwenRealtimeBridge(
      transportFactory: transportFor(transport),
      audioSink: sink,
      credentialFetch: stubCredential,
      leakDetector: LeakDetector(toolNames: ['start_set']),
      nowMs: () => clock,
    );
    events = [];
    bridge.events.listen(events.add);
    await bridge.connect(
      systemPrompt: 'p',
      tools: const [ToolDef(name: 'start_set', description: 'd')],
    );
  });

  tearDown(() async {
    await bridge.close();
  });

  group('connect 与工具格式', () {
    test('connect 等到 session.updated 才返回', () async {
      final slow = FakeTransport(autoReply: false);
      final b = QwenRealtimeBridge(
        transportFactory: transportFor(slow),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      var connected = false;
      final connecting = b
          .connect(systemPrompt: 'p', tools: const [])
          .then((_) => connected = true);
      await waitMs(20);
      expect(connected, isFalse);
      slow.emit('session.updated', {'session': {}});
      await connecting;
      expect(connected, isTrue);
      await b.close();
    });

    test('session.update：smart_turn_v2、中文转写、指令、工具嵌套格式、默认不指定音色',
        () {
      final session =
          transport.sentOf('session.update').single['session'] as Map;
      expect(session['turn_detection'], {'type': 'smart_turn_v2'});
      expect(session['input_audio_transcription'], {'language': 'zh'});
      expect(session['instructions'], 'p');
      expect(session['voice'], isNull);
      expect(session['tools'], [
        {
          'type': 'function',
          'function': {
            'name': 'start_set',
            'description': 'd',
            'parameters': {'type': 'object', 'properties': {}},
          },
        },
      ]);
    });

    test('工具定义转 function 嵌套格式', () {
      const tools = [
        ToolDef(
          name: 'start_set',
          description: '开始一组',
          parameters: {
            'type': 'object',
            'properties': {'reps': {'type': 'integer'}},
          },
        ),
      ];
      final converted = QwenRealtimeBridge.toRealtimeTools(tools);
      expect(converted.single['type'], 'function');
      final fn = converted.single['function'] as Map;
      expect(fn['name'], 'start_set');
      expect(fn['description'], '开始一组');
      expect(fn['parameters'], tools.single.parameters);
    });

    test('音色在首次建会话时被拒：去掉音色重连一次', () async {
      final rejected = FakeTransport()
        ..sessionError = {
          'type': 'invalid_request_error',
          'code': 'invalid_voice',
          'message': 'voice not found',
        };
      final ok = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async =>
            rejected.closed ? ok : rejected,
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
        voice: 'somevoice',
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      expect(
        (rejected.sentOf('session.update').single['session'] as Map)['voice'],
        'somevoice',
      );
      expect(
        (ok.sentOf('session.update').single['session'] as Map)['voice'],
        isNull,
      );
      await b.close();
    });
  });

  group('观察与发声控制', () {
    test('不要求回应的观察只写上下文，不触发', () {
      bridge.sendObservation('[观察] 他做完了第 1 次', respond: false);
      final item = transport.sentOf('conversation.item.create').single['item']
          as Map<String, Object?>;
      expect(item['role'], 'user');
      expect((item['content'] as List).single['text'], '他做完了第 1 次',
          reason: '方括号标记不进模型');
      expect(transport.sentOf('response.create'), isEmpty);
    });

    test('要求回应：写上下文 + response.create，max_output_tokens 透传', () {
      bridge.sendObservation(
        '[观察] 事实\n[需要回应] 该你开口了',
        respond: true,
        priority: ObservationPriority.high,
        maxOutputTokens: 40,
      );
      final text = (transport.sentOf('conversation.item.create').single['item']
          as Map)['content'] as List;
      expect(text.single['text'], '事实\n你的回合：该你开口了');
      expect(transport.sentOf('response.create').single['response'],
          {'max_output_tokens': 40});
    });

    test('安全提醒正在说时，报数只进上下文不打断', () {
      bridge.sendObservation('停下', respond: true, priority: ObservationPriority.safety);
      bridge.sendObservation('第 2 次', respond: true);
      expect(transport.sentOf('response.create'), hasLength(1));
      expect(transport.sentOf('conversation.item.create'), hasLength(2));
    });

    test('高优先级顶掉普通回复：旧回复不播，结束后补触发', () async {
      bridge.sendObservation('第 1 次', respond: true);
      bridge.sendObservation(
        '他在跟你说话',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.sentOf('response.create'), hasLength(1),
          reason: '旧回复没结束，先等着');
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0, reason: '被打断的旧回复从头到尾都不播');
      expect(events.whereType<CoachTranscript>(), isEmpty);
      expect(transport.sentOf('response.cancel'), hasLength(1),
          reason: '回复已开始，让服务端早点结束它');
      transport.emit('response.done', replyDone);
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('过期观察的首包到达时作废不播', () async {
      bridge.sendObservation(
        '第 1 次',
        respond: true,
        expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
      );
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0);
      expect(events.whereType<CoachAudioStart>(), isEmpty);
    });

    test('App 主动打断：清播放，回复生成中才发 response.cancel', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      bridge.cancelCurrentResponse();
      await pump();
      expect(sink.flushed, greaterThanOrEqualTo(1));
      expect(transport.sentOf('response.cancel'), hasLength(1));
      // 服务端照常结束这路回复：之后的字幕、结束事件都不算数。
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '旧回复'});
      transport.emit('response.audio.delta', audioDelta(frame()));
      transport.emit('response.done', replyDone);
      await pump();
      expect(events.whereType<CoachTranscript>(), isEmpty);
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
      expect(sink.written, 1, reason: '打断后的音频帧不再写');
    });

    test('回复已结束（只剩本地在播）时打断：不发 response.cancel', () async {
      transport.replyAudio('旧回复', frame());
      bridge.cancelCurrentResponse();
      expect(transport.sentOf('response.cancel'), isEmpty);
    });

    test('收音模式：muted 不上传，full/intentOnly 上传', () {
      final pcm = Uint8List(1280); // 正好一帧
      bridge.setListenMode(ListenMode.muted);
      bridge.pushMicAudio(pcm);
      expect(transport.sentOf('input_audio_buffer.append'), isEmpty);
      bridge.setListenMode(ListenMode.intentOnly);
      bridge.pushMicAudio(pcm);
      bridge.setListenMode(ListenMode.full);
      bridge.pushMicAudio(pcm);
      expect(transport.sentOf('input_audio_buffer.append'), hasLength(2));
    });
  });

  group('事件映射', () {
    test('用户整句转写 → UserTranscript', () async {
      transport.emit('conversation.item.input_audio_transcription.delta',
          {'item_id': 'i1', 'text': '今'});
      transport.emit('conversation.item.input_audio_transcription.completed',
          {'item_id': 'i1', 'transcript': ' 今天练什么 '});
      await pump();
      expect(events.whereType<UserTranscript>().single.text, '今天练什么');
    });

    test('用户开口：停下教练、清播放、注入「只听到哪」，不发 response.cancel',
        () async {
      transport.replyAudio('好的，我们开始。先做第一组。然后休息。', halfSecond());
      clock = 100; // 播了 100ms
      transport.emit('input_audio_buffer.speech_started');
      await pump();
      expect(events.whereType<UserSpeechStart>(), hasLength(1));
      expect(sink.flushed, greaterThanOrEqualTo(1));
      expect(transport.sentOf('response.cancel'), isEmpty,
          reason: '用户插话由服务端取消回复，App 不发 cancel');
      final note = (systemNotes(transport).single['content'] as List)
          .single['text'] as String;
      expect(note, contains('「好的」'));
      expect(note, contains('不要复述'));
      // 服务端取消的回复：不会再发音频结束事件。
      transport.emit('response.done', replyCancelled);
      await pump();
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
    });

    test('回复已经播完才开口：不注入', () async {
      transport.replyAudio('好的，我们开始。', halfSecond());
      clock = 1000;
      transport.emit('input_audio_buffer.speech_started');
      await pump();
      expect(systemNotes(transport), isEmpty);
      expect(sink.flushed, 0);
    });

    test('生成中被打断：用已到的字幕算「只听到哪」', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '好的，我们开始。'});
      transport.emit('response.audio.delta', audioDelta(halfSecond()));
      clock = 250;
      transport.emit('input_audio_buffer.speech_started');
      await pump();
      final note = (systemNotes(transport).single['content'] as List)
          .single['text'] as String;
      expect(note, contains('「好的」'));
    });

    test('turn_invalid 和环境音转写：不清播放、不发 UserTranscript', () async {
      transport.replyAudio('好。', halfSecond());
      transport.emit('input_audio_buffer.speech_stopped', {'reason': 'turn_invalid'});
      transport.emit('conversation.item.ambient_audio_transcription.delta',
          {'text': '嗯'});
      transport.emit('conversation.item.ambient_audio_transcription.completed',
          {'transcript': '嗯'});
      transport.emit('input_audio_buffer.speech_stopped', {'reason': 'end_of_turn'});
      await pump();
      expect(events.whereType<UserTranscript>(), isEmpty);
      expect(events.whereType<UserSpeechStart>(), isEmpty);
      expect(sink.flushed, 0);
      expect(systemNotes(transport), isEmpty);
    });

    test('只取转写（intentOnly）：服务端一开始回复就取消，音频不播', () async {
      bridge.setListenMode(ListenMode.intentOnly);
      transport.emit('input_audio_buffer.speech_started');
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '不该说'});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
      expect(sink.written, 0);
      expect(events.whereType<CoachTranscript>(), isEmpty);
      transport.emit('response.done', replyCancelled);
      await pump();
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
    });

    test('教练字幕完成 → CoachTranscript（去掉舞台提示）', () async {
      transport.replyText('[说话] 嗯，对……');
      await pump();
      expect(events.whereType<CoachTranscript>().single.text, '嗯，对……');
    });

    test('音频首包 → CoachAudioStart；播完 → CoachAudioEnd 带同一 responseId',
        () async {
      transport.replyAudio('好。', frame());
      await pump();
      expect(events.whereType<CoachAudioStart>().single.responseId, 'r1');
      clock = 50;
      await waitMs(30);
      final end = events.whereType<CoachAudioEnd>().single;
      expect(end.responseId, 'r1');
    });

    test('空回复（只有文字没有音频）不发音频起止事件', () async {
      transport.replyText('好的。');
      await pump();
      expect(events.whereType<CoachAudioStart>(), isEmpty);
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
    });

    test('工具调用 → ToolCallEvent，入参原样带回', () async {
      transport.emit('response.output_item.done', {
        'response_id': 'r1',
        'item': {
          'type': 'function_call',
          'call_id': 'call_1',
          'name': 'start_set',
          'arguments': '{"reps":12}',
        },
      });
      transport.emit('response.done', replyDone);
      await pump();
      final call = events.whereType<ToolCallEvent>().single.call;
      expect(call.callId, 'call_1');
      expect(call.name, 'start_set');
      expect(call.arguments, {'reps': 12});
    });
  });

  group('错误与重连', () {
    test('invalid_request_error 不断连接；被拒的触发放掉发声槽', () async {
      transport.responseError = {
        'type': 'invalid_request_error',
        'code': 'response_in_progress',
        'message': 'Cannot create response while another response is in progress.',
      };
      bridge.sendObservation('第 1 次', respond: true);
      await pump();
      expect(events.whereType<Disconnected>(), isEmpty);
      // 槽已放掉：下一次观察能再触发。
      bridge.sendObservation('第 2 次', respond: true);
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('server_error：自动重连一次，回放历史，发 Reconnected', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: transportChain(first, second),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.emit('conversation.item.input_audio_transcription.completed',
          {'transcript': '今天练什么'});
      first.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '练背'});
      first.emit('response.done', replyDone);
      await pump();
      first.emit('error', {
        'error': {'type': 'server_error', 'code': 'internal', 'message': 'boom'},
      });
      await waitMs(20);
      await pump();
      expect(got.whereType<Reconnected>(), hasLength(1));
      expect(got.whereType<Disconnected>(), isEmpty);
      final replayed = second
          .sentOf('conversation.item.create')
          .map((m) => (m['item'] as Map)['content'])
          .toList();
      expect(replayed, [
        [
          {'type': 'input_text', 'text': '今天练什么'},
        ],
        [
          {'type': 'output_text', 'text': '练背'},
        ],
      ]);
      await b.close();
    });

    test('连接直接断开且重连失败：发 Disconnected', () async {
      final first = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async =>
            first.closed ? throw StateError('network down') : first,
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.drop();
      await waitMs(20);
      await pump();
      expect(got.whereType<Disconnected>(), hasLength(1));
      expect(got.whereType<Reconnected>(), isEmpty);
      await b.close();
    });
  });

  group('工具结果与泄露防护', () {
    List<Map<String, Object?>> toolResults() => [
      for (final m in transport.sentOf('conversation.item.create'))
        if ((m['item'] as Map)['type'] == 'function_call_output')
          m['item'] as Map<String, Object?>,
    ];

    test('记账型结果只写回不触发', () {
      bridge.sendToolResult('call_1', {'ok': true}, respond: false);
      expect(toolResults().single['output'], '{"ok":true}');
      expect(transport.sentOf('response.create'), isEmpty);
    });

    test('要回话的结果：空闲时直接触发，忙时等回复结束', () async {
      bridge.sendToolResult('call_1', {'ok': true});
      expect(toolResults(), hasLength(1));
      expect(transport.sentOf('response.create'), hasLength(1));
      transport.emit('response.created', {'response': {'id': 'r1'}});
      bridge.sendToolResult('call_2', {'ok': true});
      expect(toolResults(), hasLength(2));
      expect(transport.sentOf('response.create'), hasLength(1));
      transport.emit('response.done', replyDone);
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('教练转写出现系统内容：取消回复、发 LeakDetected、补发一次', () async {
      bridge.sendObservation(
        '他在跟你说话',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '[观察] 系统日志如下'});
      await pump();
      expect(events.whereType<LeakDetected>().single.kind, 'marker');
      expect(events.whereType<CoachTranscript>(), isEmpty);
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0, reason: '被拦的回复不播');
      expect(transport.sentOf('response.cancel'), hasLength(1));
      transport.emit('response.done', replyCancelled);
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2),
          reason: '他的话要有人回，补发一次');
    });
  });

  group('rollover 与静音', () {
    test('rollover 首选热更新指令', () async {
      bridge.sendObservation('第 1 次', respond: false);
      await bridge.rollover('新提示词');
      expect(transport.sentOf('session.update').last['session'],
          {'instructions': '新提示词'});
      expect(transport.closed, isFalse);
    });

    test('热更新被拒：关闭旧连接，用新指令重建并回放历史', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: transportChain(first, second),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      b.sendObservation('他做完了第 1 次', respond: false);
      first.sessionError = {
        'type': 'invalid_request_error',
        'message': 'not allowed',
      };
      await b.rollover('新提示词');
      expect(first.closed, isTrue);
      final session = second.sentOf('session.update').single['session'] as Map;
      expect(session['instructions'], '新提示词');
      final replayed = second.sentOf('conversation.item.create').single['item']
          as Map<String, Object?>;
      expect((replayed['content'] as List).single['text'], '他做完了第 1 次');
      await b.close();
    });

    test('教练静音：普通回复不出声，取消后恢复', () async {
      bridge.setOutputMuted(true);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0);
      bridge.setOutputMuted(false);
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 1);
    });

    test('静音不打断正在说的安全提醒', () async {
      bridge.sendObservation('先停下休息', respond: true, priority: ObservationPriority.safety);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      bridge.setOutputMuted(true);
      expect(sink.flushed, 0);
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 2, reason: '安全提醒照常播');
    });
  });
}
```

- [ ] **Step 3: 运行确认失败**

Run: `flutter test test/voice/qwen_realtime_bridge_test.dart`
Expected: 编译失败，`qwen_realtime_bridge.dart` 不存在。

- [ ] **Step 4: 公共常量**

`lib/voice/realtime/realtime_bridge.dart`：把第 9–10 行（`nuiSessionStartTimeout` 及其注释）移到 `nui_realtime_bridge.dart` 顶层（`nui_chat_client.dart` 从那里 import），`enum ListenMode` 之后加：

```dart
/// 实时双工模型。
const defaultRealtimeModel = 'qwen-audio-3.1-realtime-flash';

/// Lina 的音色（服务端音色名）。为空时用服务端默认音色。
/// 构建时可用 `--dart-define=LINA_COACH_VOICE=<音色名>` 指定。
const coachVoiceDefault = String.fromEnvironment('LINA_COACH_VOICE');
```

旧 NUI 文件继续用平移过去的 `nuiSessionStartTimeout`，全量测试保持全过。Task 8 换掉对话页、Task 10 移出旧文件时它一起消失。

- [ ] **Step 5: 实现会话桥**

`lib/voice/realtime/qwen_realtime_bridge.dart`：

```dart
import 'dart:async';
import 'dart:typed_data';

import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';
import 'audio_sink.dart';
import 'credential_retry.dart' show connectWithCredentialRetry;
import 'heard_up_to.dart';
import 'latency_log.dart';
import 'leak_detector.dart';
import 'realtime_bridge.dart';
import 'realtime_session.dart';
import 'realtime_socket.dart';
import 'voice_slot.dart';

/// 去掉模型自己编的舞台提示，比如“[说话]”“【停顿】”“（笑）”。
///
/// 真机实测她的转写里出现了“[说话] 嗯，对……”。这不是我们的系统标记，
/// 不当成泄露取消回复（会把她的结束语一起掐掉），只从文字里去掉，
/// 免得进记忆、进对话框。最多 6 个字、不含空格的才算标签。
String stripStageCues(String text) => text
    .replaceAll(RegExp(r'[\[【（(][^\]】）)\s]{1,6}[\]】）)]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// 24kHz 16bit 单声道：每毫秒 48 字节。
const _bytesPerMs = 48;

/// 本地还剩这么多没播，才算“他没听完”（尾音不算）。
const _unplayedThresholdMs = 200;

/// 千问实时语音（直连 WebSocket）的会话桥：训练页与通话页共用。
///
/// 轮次和打断由服务端 smart_turn_v2 裁决，端侧没有本地 VAD：
/// - 用户开口（服务端 speech_started）：清本地播放；正在生成的回复由服务端取消；
///   他没听完的那句话记一条系统消息，模型不复述；
/// - App 主动打断（静音、泄露拦截、新观察替换）：回复生成中才发 response.cancel；
/// - 断线自动重连一次，回放最近 10 轮对话。
class QwenRealtimeBridge implements RealtimeBridge {
  QwenRealtimeBridge({
    required this.audioSink,
    TransportFactory? transportFactory,
    Future<QwenRealtimeCredential> Function({bool forceRefresh})?
    credentialFetch,
    this.model = defaultRealtimeModel,
    this.voice = coachVoiceDefault,
    this.cancelWait = const Duration(milliseconds: 1500),
    this.logArea = 'train',
    LeakDetector? leakDetector,
    LatencyLog? latencyLog,
    int Function()? nowMs,
  }) : _transportFactory = transportFactory ?? openQwenSocket,
       _credentialFetch = credentialFetch ?? fetchRealtimeCredential,
       _leakOverride = leakDetector,
       latency = latencyLog ?? LatencyLog(),
       _nowMs = nowMs ?? _defaultClock();

  final TransportFactory _transportFactory;
  final Future<QwenRealtimeCredential> Function({bool forceRefresh})
  _credentialFetch;
  final AudioSink audioSink;
  final LatencyLog latency;
  final int Function() _nowMs;

  /// 日志分区：train / call。
  final String logArea;

  final String model;

  /// 音色。为空时用服务端默认音色。
  final String voice;

  /// 服务端拒绝过这个音色：之后的会话（含重建）都不再带它。
  bool _voiceRejected = false;

  bool get _sendVoice =>
      voice.isNotEmpty && voice != 'default' && !_voiceRejected;

  /// 取消旧回复后，等它的 responseDone 最多这么久；还没等到就当它已经结束。
  final Duration cancelWait;

  /// 用户按了「教练静音」：模型照常运行，只是不出声（计数和纠错不受影响）。
  /// 安全提醒除外，仍然播放。
  bool outputMuted = false;

  /// 设置静音。静音时停掉正在播的那一句，但安全提醒正在说时不打断它。
  void setOutputMuted(bool muted) {
    outputMuted = muted;
    if (!muted) return;
    if (_slot.active?.priority == ObservationPriority.safety) return;
    _flushPlayback();
  }

  final _events = StreamController<BridgeEvent>.broadcast();
  final _slot = VoiceSlot();
  final _transcript = StringBuffer();
  /// 最近 10 轮对话，重连和 rollover 时交给新会话回放。
  final _history = <Map<String, Object?>>[];

  final LeakDetector? _leakOverride;
  LeakDetector _leak = LeakDetector();
  RealtimeSession? _session;
  StreamSubscription<RealtimeEvent>? _sub;
  List<ToolDef> _tools = const [];
  String _prompt = '';
  int _nextId = 0;
  bool _closed = false;
  bool _connected = false;

  ListenMode _listenMode = ListenMode.full;

  /// 一条回复正在服务端生成（response.created 到 response.done 之间）。
  bool _responseInProgress = false;

  /// response.create 已发出，还没等到回复开始或报错。
  bool _createInFlight = false;

  /// 当前这路回复已被丢弃：剩下的音频不播、字幕不发。
  bool _dropActive = false;

  /// 这路回复已经发过 response.cancel（重复发会被服务端拒绝）。
  bool _cancelSent = false;

  String _currentResponseId = '';
  bool _firstAudioSeen = false;
  bool _transcriptEmitted = false;
  bool _leaked = false;
  bool _leakRetried = false;

  /// 取消之后到达的在途音频帧直接丢弃，直到下一条回复开始。
  bool _dropIncomingAudio = false;

  /// 当前占着槽的请求的输出上限，泄露补发时沿用。
  int? _activeMaxTokens;
  LatencyRecord? _record;

  // ── 播放进度（按字节）──────────────────────────────────
  //
  // 服务端发音频比实时快得多，用户插话时多半本地还积压着没播完的。
  // 交给播放器的字节数按 48 字节/毫秒折算成播放到的位置，用来算
  // 「他实际听到了哪一句」。

  /// 交给播放器、按实时速度估算还没播完的音频播完的时刻。
  int _playingUntilMs = 0;

  /// 上次清播放以来交给播放器的总字节数。
  int _queuedBytes = 0;

  /// 最近一条带音频的回复：在播放队列里的起点、字节数、字幕。
  int _replyQueueStart = 0;
  int _replyBytes = 0;
  String _replyText = '';

  Timer? _playOverTimer;

  /// responseDone 已到、等播放排空后再发 CoachAudioEnd 的那条回复。
  String? _doneAudioRid;

  /// 等着补发的回复（旧回复结束后触发）：同一时刻只留优先级最高的一条。
  _PendingReply? _pending;
  Timer? _pendingTimer;

  bool get _responseBusy => _responseInProgress || _createInFlight;

  static int Function() _defaultClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  @override
  Stream<BridgeEvent> get events => _events.stream;

  /// 工具定义转服务端的 function 嵌套格式。
  static List<Map<String, Object?>> toRealtimeTools(List<ToolDef> tools) => [
    for (final t in tools)
      {
        'type': 'function',
        'function': {
          'name': t.name,
          'description': t.description,
          'parameters': t.parameters,
        },
      },
  ];

  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    _prompt = systemPrompt;
    _tools = tools;
    _leak = _leakOverride ?? LeakDetector(toolNames: tools.map((t) => t.name));
    await _openSession(replay: false);
    linaLog(logArea, '实时会话已建立');
  }

  Future<void> _openSession({required bool replay}) async {
    final withVoice = _sendVoice;
    try {
      await _connectOnce(replay: replay);
    } catch (_) {
      // 音色是在这次建会话中被拒的：去掉音色再来一次。
      if (!_voiceRejected || !withVoice) rethrow;
      linaLog(logArea, '音色 $voice 不可用，改用默认音色');
      await _connectOnce(replay: replay);
    }
    _connected = true;
  }

  Future<void> _connectOnce({required bool replay}) =>
      connectWithCredentialRetry<void>(
        fetch: _credentialFetch,
        open: (credential) async {
          final transport = await _transportFactory(
            credential: credential,
            model: model,
          );
          final session = RealtimeSession(
            transport: transport,
            history: _history,
            logArea: logArea,
          );
          _session = session;
          _sub = session.events.listen(_onEvent);
          session.closed.then((_) => _onLinkLost(session));
          try {
            await session.configure(
              instructions: _prompt,
              tools: toRealtimeTools(_tools),
              turnDetection: const {'type': 'smart_turn_v2'},
              voice: _sendVoice ? voice : null,
            );
            if (replay) session.replay();
          } catch (_) {
            _retireSession();
            rethrow;
          }
        },
      );

  void _retireSession() {
    final session = _session;
    _session = null;
    unawaited(_sub?.cancel());
    _sub = null;
    if (session != null) {
      unawaited(session.close().catchError((Object _) {}));
    }
  }

  void _onLinkLost(RealtimeSession session) {
    if (_closed || !identical(_session, session)) return;
    linaLog(logArea, '连接断开，自动重连');
    final wasConnected = _connected;
    _connected = false;
    _retireSession();
    _responseInProgress = false;
    _createInFlight = false;
    _dropActive = false;
    _dropIncomingAudio = false;
    _flushPlayback();
    unawaited(_reconnect(notify: wasConnected));
  }

  Future<void> _reconnect({required bool notify}) async {
    try {
      await _openSession(replay: true);
    } catch (e) {
      linaLog(logArea, '重连失败：${e.runtimeType}');
      if (!_events.isClosed) _events.add(const Disconnected('重连失败'));
      return;
    }
    linaLog(logArea, '重连成功，已回放最近对话');
    if (notify && !_events.isClosed) _events.add(const Reconnected());
  }

  @override
  void sendObservation(
    String text, {
    required bool respond,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) {
    if (_closed || _session == null) return;
    final id = ++_nextId;
    final t1 = _nowMs();

    // 观察一律先写入上下文（不触发回答）。内容只来自编排器，日志不进模型。
    final context = _asContext(text);
    if (context.isNotEmpty) {
      _session!.createItem(role: 'user', text: context);
    }
    if (!respond) return;

    final request = SlotRequest(
      id: id,
      priority: priority,
      createdAt: DateTime.now(),
      expiresAt: expiresAt,
    );
    // 上一句还在播：平常的回合（报数）只进上下文，不排队积压。
    if (priority == ObservationPriority.normal && _nowMs() < _playingUntilMs) {
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    if (!_slot.canPreempt(request)) {
      // 安全语音正在说，报数不打断，直接作废。
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    final replaced = _slot.acquire(request);
    if (replaced != null) cancelCurrentResponse();
    _activeMaxTokens = maxOutputTokens;
    if (priority != ObservationPriority.normal) {
      // 新的、要回答的请求自己带着上下文回答：等着补发的那条不用了。
      _clearPendingReply();
      _leakRetried = false;
    }
    if (_responseBusy) {
      // 服务端上一条回复还没结束：现在触发会被拒绝。槽先空出来，
      // 等 responseDone（或超过 cancelWait）后补触发。
      _slot.release(id);
      _queueReply(
        priority: priority,
        maxTokens: maxOutputTokens,
        expiresAt: expiresAt,
      );
      return;
    }
    _trigger(id, priority.name, maxOutputTokens, t1);
  }

  void _trigger(int id, String kind, int? maxOutputTokens, int t1) {
    _record = latency.start(id, kind, t0: t1)
      ..t1 = t1
      ..t2 = _nowMs();
    _createInFlight = true;
    _session?.responseCreate(maxOutputTokens: maxOutputTokens);
  }

  @override
  void cancelCurrentResponse() {
    _dropCurrent();
    if (_responseInProgress) _cancelNow();
  }

  /// 本地丢弃当前回复：剩下的音频不播、字幕不发，播放缓冲清空。
  void _dropCurrent() {
    if (_responseBusy) {
      _dropActive = true;
      _dropIncomingAudio = true;
    }
    _flushPlayback();
    final rec = _record;
    if (rec != null && rec.t4 == null) rec.cancelled = true;
  }

  void _cancelNow() {
    if (_cancelSent) return;
    _cancelSent = true;
    _session?.responseCancel();
  }

  /// 清空本地播放（取消/静音/断线共用）。
  void _flushPlayback() {
    unawaited(audioSink.flush().catchError((Object _) {}));
    _playOverTimer?.cancel();
    _playOverTimer = null;
    _playingUntilMs = 0;
    _queuedBytes = 0;
    _replyBytes = 0;
    _replyQueueStart = 0;
    _doneAudioRid = null;
  }

  @override
  void setListenMode(ListenMode mode) => _listenMode = mode;

  @override
  void pushMicAudio(Uint8List pcm16) {
    if (_closed || !_connected || pcm16.isEmpty) return;
    if (_listenMode == ListenMode.muted) return;
    _session?.appendAudio(pcm16);
  }

  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
  }) {
    if (_closed || _session == null) return;
    if (!respond) {
      // 记账型工具：只写回结果，教练保持安静。
      _session!.createItem(
        type: 'function_call_output',
        callId: callId,
        output: result,
      );
      return;
    }
    if (_responseBusy) {
      // 调用工具的那条回复还没结束：结果先静默写回，结束后再触发回答。
      _session!.createItem(
        type: 'function_call_output',
        callId: callId,
        output: result,
      );
      _queueReply(priority: ObservationPriority.high);
      return;
    }
    _record = latency.start(++_nextId, 'tool_result', t0: _nowMs())
      ..t1 = _nowMs()
      ..t2 = _nowMs();
    _session!.createItem(
      type: 'function_call_output',
      callId: callId,
      output: result,
    );
    _createInFlight = true;
    _session!.responseCreate();
  }

  // ── 补发回复 ──────────────────────────────────────────

  void _queueReply({
    required ObservationPriority priority,
    int? maxTokens,
    DateTime? expiresAt,
  }) {
    final cur = _pending;
    // 等着补发的是更高优先级的（安全回复）：低一级的不能顶掉它。
    if (cur != null && cur.priority.index < priority.index) return;
    _pending = _PendingReply(priority, maxTokens, expiresAt);
    _pendingTimer?.cancel();
    _pendingTimer = Timer(cancelWait, () {
      _pendingTimer = null;
      // 旧回复迟迟不结束（连接卡住）：不再等，直接触发。
      _flushPendingReply(force: true);
    });
  }

  void _clearPendingReply() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _pending = null;
  }

  void _flushPendingReply({bool force = false}) {
    final p = _pending;
    if (p == null) return;
    if (!force && _responseBusy) return;
    _clearPendingReply();
    // 到期未开口：作废，不再触发。
    if (p.expiresAt != null && DateTime.now().isAfter(p.expiresAt!)) {
      linaLog(logArea, '补发的回复已过期，作废');
      return;
    }
    final request = SlotRequest(
      id: ++_nextId,
      priority: p.priority,
      createdAt: DateTime.now(),
      expiresAt: p.expiresAt,
    );
    if (!_slot.canPreempt(request)) return;
    _slot.acquire(request);
    _activeMaxTokens = p.maxTokens;
    _trigger(request.id, 'pending_${p.priority.name}', p.maxTokens, _nowMs());
  }

  // ── 服务端事件 ────────────────────────────────────────

  void _onEvent(RealtimeEvent e) {
    switch (e) {
      case ResponseCreated(:final responseId):
        _onResponseStarted();
        _newResponse(responseId);
        if (_listenMode == ListenMode.intentOnly) {
          // 只要转写：服务端一开口就取消，这一路从头到尾都不要。
          final active = _slot.active;
          if (active != null) _slot.release(active.id);
          _dropActive = true;
          _dropIncomingAudio = true;
          _cancelNow();
        }
      case CoachTextDelta(:final responseId, :final text):
        _onResponseStarted();
        _attachResponse(responseId);
        _transcript.write(text);
        _checkLeak();
      case CoachTextDone(:final responseId, :final text):
        _onResponseStarted();
        _attachResponse(responseId);
        _transcript
          ..clear()
          ..write(text);
        _checkLeak();
        _emitCoachTranscript();
      case CoachAudioDelta(:final responseId, :final pcm):
        _onAudioData(responseId, pcm);
      case FunctionCallRequested():
        _onToolCall(e);
      case ResponseFinished(:final status):
        _onResponseDone(cancelled: status == 'cancelled');
      case SpeechStarted():
        _onUserSpeech();
      case UserHeard(text: final text) when text.isNotEmpty:
        _leakRetried = false;
        linaLog(logArea, '听到用户：$text');
        if (!_events.isClosed) _events.add(UserTranscript(text));
      case SpeechStopped(:final reason):
        linaLog(logArea, '用户说完了${reason == null ? '' : '（$reason）'}');
      case AmbientTranscript(:final text):
        linaLog(logArea, '环境音转写（不触发回复）：$text');
      case ServerError(:final type, :final message):
        _onServerError(type, message);
      case UserHeard() || UnknownEvent():
        break;
    }
  }

  /// 服务端开始回这条 response.create 了（音频/字幕/工具调用任一到达）。
  void _onResponseStarted() {
    _responseInProgress = true;
    _createInFlight = false;
    if (!_dropActive) {
      _dropIncomingAudio = false;
    } else {
      // 回复开始前就被 App 丢弃：让服务端早点结束它，等着补发的回复不用干等。
      _cancelNow();
    }
  }

  /// 回复边界：开一条新回复，重置转写/泄露/首包状态。
  void _newResponse(String responseId) {
    _currentResponseId = responseId;
    _cancelSent = false;
    _transcript.clear();
    _transcriptEmitted = false;
    _leaked = false;
    _firstAudioSeen = false;
    _adoptSlot();
  }

  /// 服务端自发的回复（用户说话后自动回答）没有占槽，给它占一个普通槽，
  /// 否则静音、优先级、泄露补发都没有归属。
  void _adoptSlot() {
    if (_slot.active != null || _dropActive) return;
    _slot.acquire(
      SlotRequest(
        id: ++_nextId,
        priority: ObservationPriority.normal,
        createdAt: DateTime.now(),
      ),
    );
  }

  /// 事件归属：带新 responseId 就开新边界，否则沿用当前回复。
  void _attachResponse(String responseId) {
    if (responseId.isNotEmpty && responseId != _currentResponseId) {
      _newResponse(responseId);
    } else {
      _adoptSlot();
    }
  }

  void _emitCoachTranscript() {
    if (_transcriptEmitted || _dropActive) return;
    _transcriptEmitted = true;
    final text = stripStageCues(_transcript.toString());
    if (!_leaked && text.isNotEmpty && !_events.isClosed) {
      _events.add(CoachTranscript(_currentResponseId, text));
    }
  }

  void _onAudioData(String responseId, Uint8List pcm) {
    if (pcm.isEmpty) return;
    if (_dropIncomingAudio) return; // 取消后在途的旧音频
    _attachResponse(responseId);
    if (_leaked) return;
    final active = _slot.active;
    if (!_firstAudioSeen) {
      // 过期作废：首包到达时已超过有效期，不再播放。
      if (active != null && active.isExpired(DateTime.now())) {
        linaLog(logArea, '回复来得太晚，作废不播');
        _record?.expired = true;
        _dropActive = true;
        _dropIncomingAudio = true;
        _slot.release(active.id);
        return;
      }
      _firstAudioSeen = true;
      _replyQueueStart = _queuedBytes;
      _replyBytes = 0;
      final now = _nowMs();
      _record?.t3 = now;
      _record?.t4 = now; // 写入播放缓冲即视为开始播放；蓝牙延迟另计。
      if (!_events.isClosed) _events.add(CoachAudioStart(_currentResponseId));
    }
    if (outputMuted && active?.priority != ObservationPriority.safety) return;
    // 上一段还没播完就接在后面。
    final now = _nowMs();
    final start = _playingUntilMs > now ? _playingUntilMs : now;
    _playingUntilMs = start + pcm.length ~/ _bytesPerMs;
    _queuedBytes += pcm.length;
    _replyBytes += pcm.length;
    audioSink.write(pcm);
    // 排空时刻：回复已 done 的话这时才发 CoachAudioEnd。
    _playOverTimer?.cancel();
    _playOverTimer = Timer(
      Duration(milliseconds: _playingUntilMs - now),
      _onPlaybackDrained,
    );
  }

  void _onPlaybackDrained() {
    _playOverTimer = null;
    _playingUntilMs = 0;
    _queuedBytes = 0;
    final rid = _doneAudioRid;
    if (rid != null) {
      _doneAudioRid = null;
      if (!_events.isClosed) _events.add(CoachAudioEnd(rid));
    }
  }

  void _onResponseDone({required bool cancelled}) {
    _responseInProgress = false;
    _createInFlight = false;
    final rid = _currentResponseId;
    // 被打断/丢弃的回复：不发结束事件，也不释放发声槽（槽可能已被新请求占用）。
    if (cancelled || _dropActive) {
      _dropActive = false;
      if (_slot.active == null) _transcript.clear();
    } else {
      final active = _slot.active;
      if (active != null) _slot.release(active.id);
      // 没有收到字幕完成事件时，用增量合并的转写兜底。
      _emitCoachTranscript();
      final text = stripStageCues(_transcript.toString());
      linaLog(
        logArea,
        '教练说完：${text.isEmpty ? '（没有文字）' : text}'
        '${_firstAudioSeen ? '' : '（没有收到音频）'}',
      );
      if (text.isNotEmpty) _session?.recordAssistant(text);
      if (_firstAudioSeen) {
        _replyText = text;
        if (_playingUntilMs <= _nowMs()) {
          if (!_events.isClosed) _events.add(CoachAudioEnd(rid));
        } else {
          // 服务端早就发完了，手机还在播：等排空再发结束事件。
          _doneAudioRid = rid;
        }
      }
    }
    _transcript.clear();
    _transcriptEmitted = false;
    _currentResponseId = '';
    _flushPendingReply();
  }

  void _onToolCall(FunctionCallRequested e) {
    if (e.callId.isEmpty || e.name.isEmpty) return;
    _onResponseStarted();
    linaLog(logArea, '教练调用工具：${e.name} ${e.arguments}');
    if (!_events.isClosed) {
      _events.add(
        ToolCallEvent(
          ToolCall(callId: e.callId, name: e.name, arguments: e.arguments),
        ),
      );
    }
  }

  /// 用户开口（服务端判定的人声起点）：停下教练。
  /// 安全提醒不被打断；正在生成的回复由服务端取消，这里不发 response.cancel。
  /// 刚触发还没开始的回复不动：本地丢弃它只会留下沉默。
  void _onUserSpeech() {
    _leakRetried = false;
    if (!_events.isClosed) _events.add(const UserSpeechStart());
    final active = _slot.active;
    if (active != null && active.priority == ObservationPriority.safety) return;
    if (!_responseInProgress && _playingUntilMs <= _nowMs()) return;
    linaLog(logArea, '用户插话，停下教练并清空播放');
    if (_responseInProgress) _replyText = _transcript.toString();
    _noteHeardUntil();
    _dropCurrent();
    if (active != null) _slot.release(active.id);
  }

  /// 本地还有没播完的：把「他实际听到的最后一句」记进会话，模型就不会从头复述。
  void _noteHeardUntil() {
    final remainingMs = _playingUntilMs - _nowMs();
    if (_replyBytes == 0 || remainingMs < _unplayedThresholdMs) return;
    final playedBytes = _queuedBytes - remainingMs * _bytesPerMs;
    final heardBytes = (playedBytes - _replyQueueStart).clamp(0, _replyBytes);
    final heard = heardUpTo(_replyText, heardBytes / _replyBytes);
    if (heard.isEmpty) return;
    linaLog(logArea, '他只听到：「$heard」');
    _session?.createItem(role: 'system', text: interruptedNotice(heard));
  }

  void _checkLeak() {
    if (_leaked) return;
    final kind = _leak.check(_transcript.toString());
    if (kind == null) return;
    _leaked = true;
    final said = _transcript.toString();
    linaLog(
      logArea,
      '拦截：教练要念系统内容（$kind），已取消：${said.length > 40 ? said.substring(0, 40) : said}',
    );
    cancelCurrentResponse();
    final active = _slot.active;
    if (active != null) _slot.release(active.id);
    // 这条是在回答用户的话（服务端自发或高优先级请求）：拦下来以后他的话
    // 就没人回了。每句用户的话只补一次，等取消的这条结束后重新生成。
    // 组中报数（普通优先级）过期就过期，不补。
    final answeringUser =
        active == null || active.priority != ObservationPriority.normal;
    if (answeringUser && !_leakRetried) {
      _leakRetried = true;
      _queueReply(
        priority: active?.priority == ObservationPriority.safety
            ? ObservationPriority.safety
            : ObservationPriority.high,
        maxTokens: _activeMaxTokens,
      );
    }
    if (!_events.isClosed) _events.add(LeakDetected(kind, _currentResponseId));
  }

  void _onServerError(String type, String message) {
    linaLog(logArea, '服务端报错：$type $message');
    if (type == 'server_error') {
      // 服务端出错后会断开连接：按断线处理，不等它关。
      final session = _session;
      if (session != null) _onLinkLost(session);
      return;
    }
    // invalid_request_error：只是通知，连接保持。
    // 会话还没建立就报错，而且带了音色：多半是这个模型不认这个音色。
    if (!_connected && _sendVoice && !_voiceRejected) {
      _voiceRejected = true;
      linaLog(logArea, '音色 $voice 不可用，改用默认音色');
      return;
    }
    // 刚触发的回复被拒绝：它永远不会有 responseDone，槽要放掉。
    if (_createInFlight) {
      _createInFlight = false;
      final held = _slot.active;
      if (held != null) {
        _slot.release(held.id);
        _record?.expired = true;
      }
    }
  }

  /// 观察写进会话历史时去掉方括号标记（标记只是代码里的记号，模型不需要看到）。
  static String _asContext(String text) =>
      text.replaceAll('[观察] ', '').replaceAll('[需要回应] ', '你的回合：');

  @override
  Future<void> rollover(String systemPrompt) async {
    _prompt = systemPrompt;
    // 新会话从干净状态开始：旧回复的槽、转写、补发都不能带过来。
    _slot.clear();
    _clearPendingReply();
    _transcript.clear();
    _transcriptEmitted = false;
    _currentResponseId = '';
    _responseInProgress = false;
    _createInFlight = false;
    _leaked = false;
    _firstAudioSeen = false;
    _dropIncomingAudio = false;
    _dropActive = false;
    _record = null;
    _flushPlayback();
    final session = _session;
    if (_connected && session != null) {
      try {
        // 首选热更新指令：保留会话上下文，无缝替换。
        await session.updateInstructions(systemPrompt);
        return;
      } catch (e) {
        linaLog(logArea, '指令热更新被拒（$e），重建会话');
      }
    }
    _connected = false;
    _retireSession();
    await _openSession(replay: true);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _connected = false;
    _clearPendingReply();
    _playOverTimer?.cancel();
    _retireSession();
    await audioSink.flush().catchError((Object _) {});
    await _events.close();
  }
}

/// 等着补发的一条回复。
class _PendingReply {
  const _PendingReply(this.priority, this.maxTokens, this.expiresAt);

  final ObservationPriority priority;
  final int? maxTokens;
  final DateTime? expiresAt;
}
```

说明两处有意为之的点：
- `_onLinkLost` 用 `identical(_session, session)` 判断，避免旧连接的关闭事件把新连接误杀。
- `rollover` 热更新成功时直接返回，`_connected` 不变。

- [ ] **Step 6: 运行确认通过**

Run: `flutter test test/voice/qwen_realtime_bridge_test.dart`
Expected: PASS，全部测试（约 30 个）。

逐条失败时先读失败信息对照上面的行为表，不要为了过测试改断言，除非是测试本身写错了期望。

- [ ] **Step 7: 静态检查**

Run: `dart analyze lib/voice/realtime/qwen_realtime_bridge.dart lib/voice/realtime/realtime_session.dart lib/voice/realtime/realtime_socket.dart test/voice`
Expected: No issues found.

#### Task 6 修复轮 1（评审裁定，必须做）

以下四条都是规格/计划已经要求、实现没做到的，按这里给出的代码改，不要另起方案。

**修复 1：用户插话后，在途事件不能再间接发 `response.cancel`。**

`_onResponseStarted` 的 else 分支本意只针对「刚触发就被 App 丢弃」的回复。
用 `_createInFlight` 区分来源：用户插话时回复早就开始了（`_createInFlight == false`），
在途的字幕/工具调用到达时不该催服务端取消。整体替换 `qwen_realtime_bridge.dart` 的
`_onResponseStarted`：

```dart
  /// 服务端开始回这条 response.create 了（音频/字幕/工具调用任一到达）。
  void _onResponseStarted() {
    // 只有「刚触发就被 App 丢弃」的回复才需要催服务端结束；用户插话由服务端
    // 自己取消，在途事件不能替它发 response.cancel。
    final droppedBeforeStart = _createInFlight && _dropActive;
    _responseInProgress = true;
    _createInFlight = false;
    if (!_dropActive) {
      _dropIncomingAudio = false;
    } else if (droppedBeforeStart) {
      _cancelNow();
    }
  }
```

**修复 2：一条回复只取消一次。**

`ResponseCreated` 分支里把 `_newResponse(responseId)` 放到 `_onResponseStarted()`
**之前**（`_newResponse` 会把 `_cancelSent` 归零，放在后面会把刚发出的取消抹掉）：

```dart
      case ResponseCreated(:final responseId):
        _newResponse(responseId);
        _onResponseStarted();
```

`_checkLeak` 开头加丢弃判断——已经丢弃的回复不再走泄露拦截，也就不会重复取消、重复补发：

```dart
  void _checkLeak() {
    if (_leaked || _dropActive) return;
```

**修复 3：`close()` / 并发建连不能留下活 socket。**

加一个建连序号字段（放在 `bool _connected = false;` 后面）：

```dart
  /// 建连序号：并发重连/rollover 时，晚到的那条已经过时。
  int _openSeq = 0;
```

整体替换 `_connectOnce`：

```dart
  Future<void> _connectOnce({required bool replay}) {
    final seq = ++_openSeq;
    return connectWithCredentialRetry<void>(
      fetch: _credentialFetch,
      open: (credential) async {
        final transport = await _transportFactory(
          credential: credential,
          model: model,
        );
        // 建连期间又 close 或又开了一条：这条已经过时，关掉别泄漏。
        if (_closed || seq != _openSeq) {
          await transport.close();
          throw StateError('会话已作废');
        }
        _retireSession();
        final session = RealtimeSession(
          transport: transport,
          history: _history,
          logArea: logArea,
        );
        _session = session;
        _sub = session.events.listen(_onEvent);
        session.closed.then((_) => _onLinkLost(session));
        try {
          await session.configure(
            instructions: _prompt,
            tools: toRealtimeTools(_tools),
            turnDetection: const {'type': 'smart_turn_v2'},
            voice: _sendVoice ? voice : null,
          );
          if (_closed || seq != _openSeq) {
            unawaited(session.close().catchError((Object _) {}));
            throw StateError('会话已作废');
          }
          if (replay) session.replay();
        } catch (_) {
          if (identical(_session, session)) _retireSession();
          rethrow;
        }
      },
    );
  }
```

`_reconnect` 的失败分支：过时的建连被作废时，连接其实已经由 newer 的那条建好了，
不能再报 `Disconnected`。整体替换：

```dart
  Future<void> _reconnect({required bool notify}) async {
    try {
      await _openSession(replay: true);
    } catch (e) {
      linaLog(logArea, '重连失败：${e.runtimeType}');
      if (_closed || _connected) return;
      if (!_events.isClosed) _events.add(const Disconnected('重连失败'));
      return;
    }
    linaLog(logArea, '重连成功，已回放最近对话');
    if (notify && !_events.isClosed) _events.add(const Reconnected());
  }
```

**修复 4：`stripStageCues` 不要两份。**

`lib/voice/realtime/nui_realtime_bridge.dart` 删掉自己那份定义和它上面的 5 行注释
（第 20–28 行那段），改成从新文件引入并转出去（`nui_chat_client.dart` 仍从这里 show 它）：

```dart
import 'qwen_realtime_bridge.dart' show stripStageCues;

export 'qwen_realtime_bridge.dart' show stripStageCues;
```

import 放在其它相对 import 一起，export 放在 import 段之后。

**修复轮 1 的新测试**（加到 `test/voice/qwen_realtime_bridge_test.dart`，
文件顶部补 `import 'dart:async';`）：

前三条加在「用户开口与打断」相关分组里（`只取转写（intentOnly）` 那条测试后面）：

```dart
    test('用户插话后在途的字幕/工具调用到达：仍然不发 response.cancel', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '好的，我们开始。'});
      transport.emit('response.audio.delta', audioDelta(halfSecond()));
      clock = 250;
      transport.emit('input_audio_buffer.speech_started');
      // 服务端取消前还在途的事件。
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '先做第一组。'});
      transport.emit('response.output_item.done', {
        'item': {
          'type': 'function_call',
          'call_id': 'c1',
          'name': 'start_set',
          'arguments': '{}',
        },
      });
      await pump();
      expect(transport.sentOf('response.cancel'), isEmpty);
    });

    test('已丢弃的回复不再走泄露拦截：不重复取消、不补发', () async {
      bridge.setListenMode(ListenMode.intentOnly);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '[观察] 系统日志如下'});
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
      expect(events.whereType<LeakDetected>(), isEmpty);
    });

    test('触发后还没开始就被丢弃：这条回复只发一次 response.cancel', () async {
      bridge.sendObservation('第 1 次', respond: true);
      bridge.cancelCurrentResponse();
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '[观察] 系统日志如下'});
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
    });
```

第四条加在「重连」分组里（`连接直接断开且重连失败` 那条后面）：

```dart
    test('重连还没建好就 rollover：过时的通道关掉，只留一条连接', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final third = FakeTransport();
      final gate = Completer<void>();
      var opens = 0;
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async {
          opens++;
          if (opens == 1) return first;
          if (opens == 2) {
            await gate.future;
            return second;
          }
          return third;
        },
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.drop(); // 触发重连，第二次建连卡在 gate
      await pump();
      await b.rollover('新提示词'); // 第三次建连
      gate.complete();
      await waitMs(20);
      await pump();
      expect(second.closed, isTrue, reason: '过时的连接要关掉');
      expect(third.closed, isFalse);
      expect(got.whereType<Disconnected>(), isEmpty);
      await b.close();
    });
```

第五条加在「connect 与工具格式」分组里：

```dart
    test('建连过程中 close：晚到的通道也要关掉', () async {
      final gate = Completer<void>();
      final t = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async {
          await gate.future;
          return t;
        },
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final connecting = b.connect(systemPrompt: 'p', tools: const []);
      await pump();
      await b.close();
      gate.complete();
      await connecting.catchError((Object _) {});
      expect(t.closed, isTrue);
    });
```

- [ ] **修复轮 1 Step A：先跑新测试确认红**

Run: `flutter test test/voice/qwen_realtime_bridge_test.dart`
Expected: 上面 5 条新测试 FAIL（其余原有用例仍 PASS）。

- [ ] **修复轮 1 Step B：按上面四处改代码，再跑**

Run: `flutter test test/voice/qwen_realtime_bridge_test.dart`
Expected: PASS，全部用例。

- [ ] **修复轮 1 Step C：全量 + 静态检查**

Run: `flutter test` 和 `dart analyze`
Expected: 全量 PASS（基线 1472 + 5 = 1477），analyze No issues found.

#### Task 6 修复轮 2（复评 Minor 收口，必须做）

只改 `lib/voice/realtime/qwen_realtime_bridge.dart` 和 `test/voice/qwen_realtime_bridge_test.dart`，三处：

**1. 过期作废要取消回复**（修复轮 1 把这条路径唯一的取消入口去掉了，属于回退）。
`_onAudioData` 的过期分支整体替换为：

```dart
      // 过期作废：首包到达时已超过有效期，不再播放。
      if (active != null && active.isExpired(DateTime.now())) {
        linaLog(logArea, '回复来得太晚，作废不播');
        _record?.expired = true;
        _dropActive = true;
        _dropIncomingAudio = true;
        _slot.release(active.id);
        _cancelNow();
        return;
      }
```

现有测试 `过期观察的首包到达时作废不播` 末尾加一条断言：

```dart
      expect(transport.sentOf('response.cancel'), hasLength(1),
          reason: '作废的回复要让服务端早点结束，别占着这一轮');
```

**2. 类注释与实际行为对齐**：静音只是不出声，并不取消生成。把类 dartdoc 里这一行

```
/// - App 主动打断（静音、泄露拦截、新观察替换）：回复生成中才发 response.cancel；
```

改成

```
/// - App 主动打断（泄露拦截、新观察替换、过期作废）：回复生成中才发 response.cancel；静音只不出声；
```

**3. `_onResponseStarted` 的注释压成一行**（注释约束：一行）：

```dart
    // 只催「刚触发就被 App 丢弃」的回复；用户插话由服务端自己取消，在途事件不发 cancel。
    final droppedBeforeStart = _createInFlight && _dropActive;
```

- [ ] **修复轮 2 Step A：先跑确认红**

Run: `flutter test test/voice/qwen_realtime_bridge_test.dart`
Expected: `过期观察的首包到达时作废不播` FAIL（cancel 数量 0），其余 PASS。

- [ ] **修复轮 2 Step B：改完再跑 + 全量 + 静态检查**

Run: `flutter test test/voice/qwen_realtime_bridge_test.dart`、`flutter test`、`dart analyze`
Expected: 37/37；全量 1477 PASS；No issues found.

---

### Task 7: 训练教练和来电通话换用 `QwenRealtimeBridge`

两个全双工入口只换实现，`RealtimeBridge` 接口不变。

**Files:**
- Modify: `lib/coach/coach_runtime.dart:8, 219-223, 390-394`
- Modify: `lib/call/call_session.dart:11, 45-57`
- Test: `test/coach/coach_runtime_test.dart`（导入区 + 第 571–605 行的静音测试）
- Test: `test/call/call_session_test.dart`（导入区 + 第 330–373 行 `speaker and echo` 整组）

**Interfaces:**
- Consumes: Task 3 `TransportFactory`；Task 4 `FakeTransport`、`stubCredential`、`transportFor`（`test/voice/fake_transport.dart`）；Task 6 `QwenRealtimeBridge`。
- Produces: `CallSession.realBridge({TransportFactory? transportFactory, AudioSink? sink, credentialFetch}) => QwenRealtimeBridge`。Task 9 的真机验收、Task 8 的对话页不依赖它。

- [ ] **Step 1: 改测试**

`test/coach/coach_runtime_test.dart`：
- 第 11 行 `import 'package:flutter_lina/voice/realtime/nui_realtime_bridge.dart';` 改成 `import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';`
- 删掉第 15 行 `import 'package:lina_realtime_nui/lina_realtime_nui.dart';`
- 第 17 行 `import '../voice/fake_nui_gateway.dart';` 改成 `import '../voice/fake_transport.dart';`
- 文件顶部没有 `import 'dart:convert';` 的话补上。

第 571–605 行的测试 `coach mute reaches the real bridge: silent, and he can unmute` 整体替换为：

```dart
    test(
      'coach mute reaches the real bridge: silent, and he can unmute',
      () async {
        final transport = FakeTransport();
        final sink = _CountingSink();
        final rt = (await CoachRuntime.start(
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: QwenRealtimeBridge(
            transportFactory: transportFor(transport),
            audioSink: sink,
            credentialFetch: stubCredential,
          ),
          mic: NoMic(),
        ))!;
        Uint8List frame() => Uint8List.fromList([1, 2, 3, 4]);

        // 开口前就按了静音：开场白不出声。
        rt.setCoachMuted(true);
        transport.emit('response.created', {'response': {'id': 'r1'}});
        transport.emit('response.audio.delta', {
          'response_id': 'r1',
          'delta': base64Encode(frame()),
        });
        await pump();
        expect(sink.written, 0);

        rt.setCoachMuted(false);
        transport.emit('response.audio.delta', {
          'response_id': 'r1',
          'delta': base64Encode(frame()),
        });
        await pump();
        expect(sink.written, 1);
        await rt.dispose();
      },
    );
```

`test/call/call_session_test.dart`：
- 第 18 行改成 `import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';`
- 第 22 行改成 `import '../voice/fake_transport.dart';`

第 330–373 行 `group('speaker and echo', ...)` 整组替换为：

```dart
  group('speaker and echo', () {
    test('a real call lets the server judge turns and transcribes in Chinese', () async {
      final transport = FakeTransport();
      final b = CallSession.realBridge(
        transportFactory: transportFor(transport),
        sink: _NullSink(),
        credentialFetch: stubCredential,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      final session = transport.sentOf('session.update').single['session'] as Map;
      // 回声消除交给系统（录音配置见 RecordMicInput.config），轮次由服务端裁决。
      expect(session['turn_detection'], {'type': 'smart_turn_v2'});
      expect(session['input_audio_transcription'], {'language': 'zh'});
      await b.close();
    });

    test('switching speaker/earpiece keeps the call running', () async {
      // 全双工下外放/听筒都随时可以打断她，切换只改路由，不改会话。
      final transport = FakeTransport();
      final real = QwenRealtimeBridge(
        transportFactory: transportFor(transport),
        audioSink: _NullSink(),
        credentialFetch: stubCredential,
        logArea: 'call',
      );
      final s = await CallSession.start(
        mode: CallMode.userInitiated,
        callId: 'c1',
        memory: memory,
        inbox: inbox,
        editor: PlanEditor(api: FakeSchedule()),
        profileLoader: StubProfile(const UserProfile()),
        bridgeFactory: () => real,
        mic: mic,
      );
      s.setSpeaker(false);
      s.setSpeaker(true);
      expect(s.controller.phase, CallPhase.active);
      await s.dispose();
    });
  });
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/coach/coach_runtime_test.dart test/call/call_session_test.dart`
Expected: 编译失败，`FakeNuiGateway` / `NuiRealtimeBridge` 找不到。

- [ ] **Step 3: 换实现**

`lib/coach/coach_runtime.dart`：
- 第 8 行改成 `import '../voice/realtime/qwen_realtime_bridge.dart';`
- 第 219–223 行改成：

```dart
      final bridge =
          bridgeOverride ??
          QwenRealtimeBridge(
            audioSink: PcmPlayerSink(voiceCommunication: true),
          );
```

- 第 390–394 行改成：

```dart
  void setCoachMuted(bool muted) {
    final b = bridge;
    if (b is! QwenRealtimeBridge) return;
    b.setOutputMuted(muted);
  }
```

`lib/call/call_session.dart`：
- 第 11 行改成 `import '../voice/realtime/qwen_realtime_bridge.dart';`
- 第 45–57 行改成：

```dart
  /// 真实通话用的语音桥（直连千问，轮次和打断由服务端裁决）。
  /// 单独拿出来，测试能注入假通道与假凭证。
  static QwenRealtimeBridge realBridge({
    TransportFactory? transportFactory,
    AudioSink? sink,
    Future<QwenRealtimeCredential> Function({bool forceRefresh})?
    credentialFetch,
  }) => QwenRealtimeBridge(
    transportFactory: transportFactory,
    audioSink: sink ?? PcmPlayerSink(voiceCommunication: true),
    credentialFetch: credentialFetch,
    logArea: 'call',
  );
```

`TransportFactory` 定义在 `realtime_socket.dart`，在 `call_session.dart` 导入区加 `import '../voice/realtime/realtime_socket.dart';`。

- [ ] **Step 4: 运行确认通过**

Run: `flutter test test/coach/coach_runtime_test.dart test/call/call_session_test.dart`
Expected: PASS，两个文件全绿（旧 NUI 文件此时还在，但这两个入口已不再用它们）。

---

### Task 8: 对话页换成 `RealtimeChatClient`

按住说话的页面不再走 SDK。对外接口和 `NuiChatClient` 一致（去掉只有 SDK 才需要的 `micKeepAlive` 和 `gateway`），页面只改类型和工厂参数。

**Files:**
- Create: `lib/voice/realtime/realtime_chat_client.dart`
- Modify: `lib/pages/coach/ai_coach_page.dart:25-26, 61-69, 120-121, 272, 284, 304, 313`
- Create: `test/voice/realtime_chat_client_test.dart`
- Modify: `test/coach/ai_coach_page_test.dart`

**Interfaces:**
- Consumes: Task 3 `TransportFactory`、`openQwenSocket`、`fetchRealtimeCredential`；Task 4 `RealtimeSession` / `RealtimeEvent`；Task 6 `stripStageCues`（`qwen_realtime_bridge.dart`）；`realtime_bridge.dart` 的 `defaultRealtimeModel`、`coachVoiceDefault`。
- Produces: `class RealtimeChatClient`，构造参数：`required String instructions`、`required List<Map<String, Object?>> tools`（扁平格式）、`required Future<Map<String, Object?>> Function(String, Map<String, Object?>) onToolCall`、`String? voice`、`TransportFactory? transportFactory`、`Future<QwenRealtimeCredential> Function({bool forceRefresh})? credentialFetch`、`String model = defaultRealtimeModel`、`Duration turnTimeout = 60s`；成员 `bool get isConnected`、`Future<String> askText(String)`、`Future<String> askAudio(Uint8List pcm16, {required void Function(Uint8List pcm24k) speak})`、`Future<void> dispose()`。

- [ ] **Step 1: 写失败的测试**

`test/voice/realtime_chat_client_test.dart`：

```dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/voice/realtime/realtime_chat_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

Future<void> pump() => Future<void>.delayed(Duration.zero);

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

/// 480 字节 = 24kHz 16bit 单声道的 10 毫秒。
Uint8List frame([int fill = 0]) => Uint8List(480)..fillRange(0, 480, fill);

/// 收到 response.create 就像真服务一样回一句“好的”。
class AutoReplyTransport extends FakeTransport {
  @override
  void send(String json) {
    super.send(json);
    if ((jsonDecode(json) as Map)['type'] != 'response.create') return;
    scheduleMicrotask(() => replyText('好的'));
  }
}

/// 第一次 response.create 回一个客户端错误事件（像密钥无效那样），之后正常。
class ErrorTransport extends FakeTransport {
  bool _failed = false;

  @override
  void send(String json) {
    super.send(json);
    if ((jsonDecode(json) as Map)['type'] != 'response.create' || _failed) {
      return;
    }
    _failed = true;
    scheduleMicrotask(
      () => emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'code': 'invalid_api_key',
          'message': 'invalid api key',
        },
      }),
    );
  }
}

void toolCall(FakeTransport t, String callId, {Map<String, Object?>? args}) {
  t.emit('response.output_item.done', {
    'response_id': 'r1',
    'output_index': 0,
    'item': {
      'type': 'function_call',
      'call_id': callId,
      'name': 'save_preference',
      'arguments': jsonEncode(args ?? const {}),
    },
  });
}

void main() {
  late FakeTransport transport;

  setUp(() => transport = FakeTransport());

  RealtimeChatClient client({
    FakeTransport? t,
    Future<QwenRealtimeCredential> Function({bool forceRefresh})? fetch,
    Duration turnTimeout = const Duration(seconds: 60),
    Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
    onToolCall,
    String? voice,
  }) {
    final c = RealtimeChatClient(
      instructions: '你是 Lina',
      tools: const [
        {
          'type': 'function',
          'name': 'save_preference',
          'description': '记下偏好',
          'parameters': {'type': 'object', 'properties': {}},
        },
      ],
      onToolCall: onToolCall ?? (name, args) async => {'ok': true},
      voice: voice,
      transportFactory: transportFor(t ?? transport),
      credentialFetch: fetch ?? stubCredential,
      turnTimeout: turnTimeout,
    );
    addTearDown(c.dispose);
    return c;
  }

  group('建连', () {
    test('手动轮次、中文转写、音色、工具转嵌套格式', () async {
      final c = client(voice: 'longanxiaoxin');
      final asking = c.askText('你好');
      await settle();
      final session = transport.sentOf('session.update').single['session'] as Map;
      expect(session['turn_detection'], isNull, reason: '按住说话：轮次由 App 决定');
      expect(session['input_audio_transcription'], {'language': 'zh'});
      expect(session['instructions'], '你是 Lina');
      expect(session['voice'], 'longanxiaoxin');
      final tools = session['tools'] as List;
      expect((tools.single as Map)['type'], 'function');
      expect(((tools.single as Map)['function'] as Map)['name'], 'save_preference');
      expect(c.isConnected, isTrue);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('会话确认后才发出提问', () async {
      final slow = FakeTransport(autoReply: false);
      final c = client(t: slow);
      final asking = c.askText('你好').catchError((Object _) => '');
      await settle();
      expect(slow.sentOf('conversation.item.create'), isEmpty, reason: '会话没建好前不发');
      expect(c.isConnected, isFalse);
      slow.emit('session.updated', {'session': {}});
      await settle();
      expect(c.isConnected, isTrue);
      expect(slow.sentOf('conversation.item.create'), hasLength(1));
      slow.replyText('好的');
      expect(await asking, '好的');
    });

    test('凭证被拒：强刷一次重试', () async {
      var fetches = 0;
      final ok = AutoReplyTransport();
      final c = RealtimeChatClient(
        instructions: 'p',
        tools: const [],
        onToolCall: (name, args) async => const {},
        transportFactory: ({required credential, required model}) async {
          // 第一次握手被拒（像缓存的凭证已失效那样），刷新凭证后放行。
          if (fetches == 1) {
            throw const WebSocketException('was not upgraded to websocket');
          }
          return ok;
        },
        credentialFetch: ({bool forceRefresh = false}) async {
          fetches++;
          expect(forceRefresh, fetches == 2, reason: '被拒后那一次要强制刷新');
          return stubCredential();
        },
      );
      addTearDown(c.dispose);
      expect(await c.askText('你好'), '好的');
      expect(fetches, 2);
    });

    test('没网：提问失败、连接失效，恢复后下一次提问重建会话', () async {
      var offline = true;
      Future<QwenRealtimeCredential> fetch({bool forceRefresh = false}) {
        if (offline) throw StateError('no network');
        return stubCredential();
      }

      final t = AutoReplyTransport();
      final c = client(t: t, fetch: fetch);
      await expectLater(c.askText('你好'), throwsStateError);
      expect(c.isConnected, isFalse);
      offline = false;
      expect(await c.askText('你好'), '好的');
      expect(c.isConnected, isTrue);
      expect(t.sentOf('session.update'), hasLength(1), reason: '第一次没建起来，第二次才建会话');
    });
  });

  group('文字问答', () {
    test('写入用户文字并触发，收集字幕到本轮结束', () async {
      final c = client();
      final asking = c.askText('今天练什么');
      await settle();
      final item = transport.sentOf('conversation.item.create').single['item'] as Map;
      expect(item['role'], 'user');
      expect((item['content'] as List).single['text'], '今天练什么');
      expect(transport.sentOf('response.create'), hasLength(1));
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '今天',
      });
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '练胸',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '今天练胸');
    });

    test('字幕完成事件覆盖增量合并的结果', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '增量残缺',
      });
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('没有文字的回复算失败', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await expectLater(
        asking,
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message', '教练没有返回内容'),
        ),
      );
    });

    test('舞台提示不进返回值', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '[说话] 好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('并发的提问串行执行，都能拿到回复', () async {
      final t = AutoReplyTransport();
      final c = client(t: t);
      final answers = await Future.wait([c.askText('一'), c.askText('二')]);
      expect(answers, ['好的', '好的']);
      final texts = t
          .sentOf('conversation.item.create')
          .map((m) => ((m['item'] as Map)['content'] as List).single['text'])
          .toList();
      expect(texts, ['一', '二']);
    });
  });

  group('语音问答', () {
    test('录音分帧上传、手动提交、触发回答，回复音频交给播放回调', () async {
      final c = client();
      final pcm = Uint8List(6400)..fillRange(0, 6400, 7);
      final spoken = <Uint8List>[];
      final asking = c.askAudio(pcm, speak: spoken.add);
      await settle();

      final sent = transport.sentOf('input_audio_buffer.append');
      expect(sent, hasLength(5), reason: '6400 字节 = 5 帧，每帧 1280 字节');
      expect(base64Decode(sent.first['audio'] as String), pcm.sublist(0, 1280));
      expect(transport.sentOf('input_audio_buffer.commit'), hasLength(1));
      final types = transport.sent.map((m) => m['type']).toList();
      expect(types.lastIndexOf('input_audio_buffer.append'), lessThan(types.indexOf('input_audio_buffer.commit')));
      expect(types.indexOf('input_audio_buffer.commit'), lessThan(types.indexOf('response.create')));

      final f1 = frame(1);
      final f2 = frame(2);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', {
        'response_id': 'r1',
        'delta': base64Encode(f1),
      });
      transport.emit('response.audio.delta', {
        'response_id': 'r1',
        'delta': base64Encode(f2),
      });
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
      expect(spoken, [f1, f2], reason: '音频边收边交给播放回调');
    });

    test('空录音直接失败', () {
      final c = client();
      expect(
        () => c.askAudio(Uint8List(0), speak: (_) {}),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('工具往返', () {
    test('结果在回复结束前就绪：写回后等 done 再补触发', () async {
      final calls = <List<Object?>>[];
      final c = client(
        onToolCall: (name, args) async {
          calls.add([name, args]);
          return {'ok': true};
        },
      );
      final asking = c.askText('记住少说点');
      await settle();
      toolCall(transport, 'c1', args: {'text': '少说点'});
      await settle();
      expect(calls, [
        ['save_preference', {'text': '少说点'}],
      ]);
      final result = transport.sentOf('conversation.item.create').last['item'] as Map;
      expect(result['type'], 'function_call_output');
      expect(result['call_id'], 'c1');
      expect(result['output'], '{"ok":true}');
      expect(transport.sentOf('response.create'), hasLength(1), reason: '回复没结束前不触发');
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2), reason: '工具结果写回后要触发继续回答');
      transport.replyText('好的');
      expect(await asking, '好的');
    });

    test('结果在回复结束后才就绪：写回并直接触发', () async {
      final handler = Completer<Map<String, Object?>>();
      final c = client(onToolCall: (name, args) => handler.future);
      final asking = c.askText('记住少说点');
      await settle();
      toolCall(transport, 'c1');
      await settle();
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await pump();
      final results = transport.sentOf('conversation.item.create').where(
        (m) => (m['item'] as Map)['type'] == 'function_call_output',
      );
      expect(results, isEmpty);
      handler.complete({'ok': true});
      await settle();
      // results 绑定的是 handler.complete 之前的旧快照，这里要重新查一次。
      expect(
        transport.sentOf('conversation.item.create').where(
          (m) => (m['item'] as Map)['type'] == 'function_call_output',
        ),
        hasLength(1),
      );
      expect(transport.sentOf('response.create'), hasLength(2));
      transport.replyText('好的');
      expect(await asking, '好的');
    });

    test('一轮问答可以多次工具往返，直到最终文字回复', () async {
      var round = 0;
      final c = client(onToolCall: (name, args) async => {'round': ++round});
      final asking = c.askText('看看计划再改');
      await settle();
      for (final id in ['c1', 'c2']) {
        toolCall(transport, id);
        await settle();
        transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
        await pump();
      }
      expect(transport.sentOf('response.create'), hasLength(3));
      transport.replyText('好的');
      expect(await asking, '好的');
    });

    test('工具处理器抛错：回传失败结果，问答不中断', () async {
      final c = client(onToolCall: (name, args) async => throw StateError('x'));
      final asking = c.askText('记住少说点');
      await settle();
      toolCall(transport, 'c1');
      await settle();
      final result = transport.sentOf('conversation.item.create').last['item'] as Map;
      expect(result['output'], '{"ok":false,"reason":"没有保存成功"}');
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await pump();
      transport.replyText('好的');
      expect(await asking, '好的');
    });
  });

  group('超时与失效', () {
    test('单轮问答超时报 TimeoutException', () async {
      final c = client(turnTimeout: const Duration(milliseconds: 30));
      await expectLater(c.askText('你好'), throwsA(isA<TimeoutException>()));
    });

    test('客户端错误只失败当前提问，连接和会话保留', () async {
      final t = ErrorTransport();
      final c = client(t: t);
      await expectLater(c.askText('你好'), throwsException);
      expect(c.isConnected, isTrue, reason: '服务端报错不该把对话上下文一起丢掉');
      expect(t.closed, isFalse);
      // 连接还在：下一问沿用同一个会话，不再发 session.update。
      // ErrorTransport 第二次 response.create 不自动回复，要先发起提问再手动回。
      final asking2 = c.askText('再问');
      await settle();
      t.replyText('好的');
      expect(await asking2, '好的');
      expect(t.sentOf('session.update'), hasLength(1));
    });

    test('回复正在出内容时的报错不失败这一轮（重复触发被拒）', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '好',
      });
      transport.emit('error', {
        'error': {'type': 'invalid_request_error', 'code': 'x', 'message': 'x'},
      });
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('server_error：提问失败，连接失效', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('error', {
        'error': {'type': 'server_error', 'code': 'internal', 'message': 'x'},
      });
      await expectLater(asking, throwsException);
      expect(c.isConnected, isFalse);
    });

    test('连接断开：提问失败，连接失效', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      final expectation = expectLater(asking, throwsException);
      transport.drop();
      await expectation;
      expect(c.isConnected, isFalse);
    });
  });

  group('释放', () {
    test('dispose：在途提问失败、连接关闭，之后不能再问', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      final expectation = expectLater(asking, throwsException);
      await c.dispose();
      await expectation;
      expect(transport.closed, isTrue);
      expect(c.isConnected, isFalse);
      await expectLater(c.askText('再问'), throwsStateError);
    });
  });
}
```

`test/coach/ai_coach_page_test.dart` 只动这几处（其余用例一字不改）：
- 第 15 行改成 `import 'package:flutter_lina/voice/realtime/realtime_chat_client.dart';`，第 23 行 `lina_realtime_nui` 的 import 删掉，第 25 行改成 `import '../voice/fake_transport.dart';`；顶部没有 `import 'dart:convert';` 的话补上。
- 第 27–83 行的 `_AutoReplyGateway`、`_ErrorGateway` 换成：

```dart
/// 收到文字提问就像真服务一样回一句“好的”。
class _AutoReplyTransport extends FakeTransport {
  @override
  void send(String json) {
    super.send(json);
    if ((jsonDecode(json) as Map)['type'] != 'response.create') return;
    scheduleMicrotask(() => replyText('好的'));
  }
}

/// 第一次提问回一个服务端 error 事件（像密钥无效那样），之后正常。
class _ErrorTransport extends FakeTransport {
  bool _failed = false;

  @override
  void send(String json) {
    super.send(json);
    if ((jsonDecode(json) as Map)['type'] != 'response.create' || _failed) {
      return;
    }
    _failed = true;
    scheduleMicrotask(
      () => emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'code': 'invalid_api_key',
          'message': 'invalid api key',
        },
      }),
    );
  }
}
```

- 第 137 行 `late FakeNuiGateway gateway;` 换成：

```dart
  /// 每个客户端一个新通道：页面重建客户端时，旧通道已经关了。
  late FakeTransport Function() makeTransport;
  final transports = <FakeTransport>[];
```

- `setUp` 里第 161 行 `gateway = _AutoReplyGateway();` 换成：

```dart
    makeTransport = _AutoReplyTransport.new;
    transports.clear();
```

- 第 177–192 行 `buildClient` 换成：

```dart
  RealtimeChatClient buildClient({
    required String instructions,
    required List<Map<String, Object?>> tools,
    required Future<Map<String, Object?>> Function(String, Map<String, Object?>)
    onToolCall,
    String? voice,
  }) => RealtimeChatClient(
    instructions: instructions,
    tools: tools,
    onToolCall: onToolCall,
    voice: voice,
    transportFactory: ({required credential, required model}) async {
      final t = makeTransport();
      transports.add(t);
      return t;
    },
    credentialFetch: fetchCredential,
  );
```

- 第 316–318 行 `with nothing configured the session carries no voice field` 的断言换成：

```dart
      expect(capturedVoice, isNull);
      final session =
          transports.single.sentOf('session.update').single['session'] as Map;
      expect(session['voice'], isNull);
```

- 第 905 行 `gateway = _ErrorGateway();` 换成 `makeTransport = _ErrorTransport.new;`
- 第 1044–1046 行换成：

```dart
      expect(sink.written, isEmpty);
      expect(
        transports.single.sentOf('input_audio_buffer.append'),
        isEmpty,
        reason: '文字提问不上传音频',
      );
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/voice/realtime_chat_client_test.dart test/coach/ai_coach_page_test.dart`
Expected: 编译失败，`RealtimeChatClient` 不存在。

- [ ] **Step 3: 实现客户端**

`lib/voice/realtime/realtime_chat_client.dart`：

```dart
import 'dart:async';
import 'dart:typed_data';

import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';
import 'credential_retry.dart';
import 'qwen_realtime_bridge.dart' show stripStageCues;
import 'realtime_bridge.dart' show defaultRealtimeModel;
import 'realtime_session.dart';
import 'realtime_socket.dart';

/// AI 教练对话页的客户端：按住说话 + 文字提问，一轮一问一答。
///
/// 和训练/通话的全双工桥接不同，这里轮次由 App 决定（`turn_detection: null`）：
/// 写入一句文字、或把录好的音频提交之后，App 自己触发回答。文字提问只收字幕
/// 不播音频；语音提问的回复音频交给 [askAudio] 的 speak 回调播放。
///
/// - 建连 10 秒超时（[connectWithCredentialRetry]），凭证被拒强刷一次重试；
/// - 单轮问答 60 秒超时；
/// - 服务端客户端错误只失败当前提问，连接保留；
/// - 连接断开或服务端错误后 [isConnected] 为 false，上层重建会话。
class RealtimeChatClient {
  RealtimeChatClient({
    required this.instructions,
    required this.tools,
    required this.onToolCall,
    this.voice,
    TransportFactory? transportFactory,
    Future<QwenRealtimeCredential> Function({bool forceRefresh})?
    credentialFetch,
    this.model = defaultRealtimeModel,
    this.turnTimeout = const Duration(seconds: 60),
  }) : _transportFactory = transportFactory ?? openQwenSocket,
       _credentialFetch = credentialFetch ?? fetchRealtimeCredential;

  /// 系统提示词（带用户档案和记忆）。
  final String instructions;

  /// 工具定义，扁平格式（type/name/description/parameters），建连时转成嵌套格式。
  final List<Map<String, Object?>> tools;

  /// 模型调用工具时回调，结果回传后模型继续回答。
  final Future<Map<String, Object?>> Function(
    String name,
    Map<String, Object?> args,
  )
  onToolCall;

  /// 音色；为空时用服务端默认音色。
  final String? voice;

  final String model;

  /// 单轮问答（含工具往返）的总超时。
  final Duration turnTimeout;

  final TransportFactory _transportFactory;
  final Future<QwenRealtimeCredential> Function({bool forceRefresh})
  _credentialFetch;

  RealtimeSession? _session;
  StreamSubscription<RealtimeEvent>? _sub;
  bool _connected = false;
  bool _disposed = false;

  /// 正在建立的连接：并发的提问共用同一次建连。
  Future<void>? _connecting;

  /// 同一时刻只跑一轮提问：转写缓冲和 pending 是整个客户端共用的。
  Future<void> _turnTail = Future<void>.value();

  Completer<String>? _pending;
  void Function(Uint8List pcm24k)? _speakTo;

  /// 整轮问答累计的文字（工具往返可能有多条回复）。
  final _reply = StringBuffer();

  /// 当前这条回复的字幕；responseDone 时并入 [_reply]。
  final _segment = StringBuffer();

  /// 这条回复正在生成（response.created 到 response.done 之间）。
  bool _responseActive = false;

  /// 这一轮发起过工具调用：done 时没有文字不算失败，等结果回传后的下一轮。
  bool _turnHadToolCall = false;

  /// 工具结果在回复结束前静默写回了：done 后要补触发一次生成。
  bool _pendingToolTrigger = false;

  /// 当前是否有可用的连接。断开或出错后为 false，上层据此重建会话。
  bool get isConnected => _connected && !_disposed;

  /// 文字提问：写入用户文字并触发回答，收集字幕直到本轮结束。不播音频。
  Future<String> askText(String text) => _serialized(() => _askText(text));

  /// 语音提问：把录好的 16kHz PCM16 上传并提交，触发回答；回复音频边收边
  /// 交给 [speak] 播放（24kHz PCM16），同时收集文字转录作为返回值。
  Future<String> askAudio(
    Uint8List pcm16, {
    required void Function(Uint8List pcm24k) speak,
  }) {
    if (pcm16.isEmpty) {
      throw const FormatException('录音为空');
    }
    return _serialized(() => _askAudio(pcm16, speak));
  }

  Future<T> _serialized<T>(Future<T> Function() body) {
    final previous = _turnTail;
    final done = Completer<void>();
    _turnTail = done.future;
    return previous.then((_) => body()).whenComplete(done.complete);
  }

  Future<void> _ensureConnected() {
    if (_disposed) throw StateError('RealtimeChatClient 已释放');
    if (_connected) return Future<void>.value();
    final inFlight = _connecting;
    if (inFlight != null) return inFlight;
    final future = _connect().whenComplete(() => _connecting = null);
    _connecting = future;
    return future;
  }

  Future<void> _connect() async {
    try {
      await connectWithCredentialRetry<void>(
        fetch: _credentialFetch,
        open: (credential) async {
          final transport = await _transportFactory(
            credential: credential,
            model: model,
          );
          final session = RealtimeSession(transport: transport, logArea: 'chat');
          _session = session;
          _sub = session.events.listen(_onEvent);
          session.closed.then((_) => _onLinkLost(session));
          try {
            await session.configure(
              instructions: instructions,
              tools: _toRealtimeTools(tools),
              turnDetection: null,
              voice: voice,
            );
          } catch (_) {
            _resetConnection();
            rethrow;
          }
        },
      );
    } catch (_) {
      _resetConnection();
      rethrow;
    }
    if (_disposed) {
      // 建连期间被释放了：这条连接没人要，关掉。
      _resetConnection();
      throw StateError('RealtimeChatClient 已释放');
    }
    _connected = true;
    linaLog('chat', '实时会话已建立');
  }

  /// 工具定义转服务端的 function 嵌套格式（页面给的是扁平 Map）。
  static List<Map<String, Object?>> _toRealtimeTools(
    List<Map<String, Object?>> tools,
  ) => [
    for (final t in tools)
      {
        'type': 'function',
        'function': {
          'name': t['name'],
          'description': t['description'],
          'parameters': t['parameters'],
        },
      },
  ];

  Future<String> _askText(String text) async {
    await _ensureConnected();
    final completer = Completer<String>();
    _beginTurn(completer, speak: null);
    _session!.createItem(role: 'user', text: text);
    _session!.responseCreate();
    return completer.future.timeout(turnTimeout);
  }

  Future<String> _askAudio(
    Uint8List pcm16,
    void Function(Uint8List pcm24k) speak,
  ) async {
    await _ensureConnected();
    final completer = Completer<String>();
    _beginTurn(completer, speak: speak);
    final session = _session!;
    session.appendAudio(pcm16);
    session.commitAudio();
    session.responseCreate();
    return completer.future.timeout(turnTimeout);
  }

  void _beginTurn(
    Completer<String> completer, {
    required void Function(Uint8List pcm24k)? speak,
  }) {
    _pending = completer;
    _speakTo = speak;
    _reply.clear();
    _segment.clear();
    _turnHadToolCall = false;
    _pendingToolTrigger = false;
  }

  // ── 服务端事件 ──────────────────────────────────────────

  void _onEvent(RealtimeEvent e) {
    switch (e) {
      case ResponseCreated():
        _responseActive = true;
      case CoachTextDelta(:final text):
        _responseActive = true;
        _segment.write(text);
      case CoachTextDone(:final text):
        _responseActive = true;
        _segment
          ..clear()
          ..write(text);
      case CoachAudioDelta(:final pcm):
        _responseActive = true;
        // 文字模式不播放。
        if (pcm.isNotEmpty && _speakTo != null) _speakTo!(pcm);
      case FunctionCallRequested(:final callId, :final name, :final arguments):
        _responseActive = true;
        _onToolCall(callId, name, arguments);
      case ResponseFinished(:final status):
        _onResponseDone(status);
      case ServerError(:final type, :final code):
        // 只记错误码，不记服务端消息原文。
        linaLog('chat', '服务端报错：$type $code');
        if (type == 'server_error') {
          // 服务端错误会断连接：这一轮失败，上层重建会话。
          _failPending('语音服务出错');
          _resetConnection();
          return;
        }
        // 回复正在出内容时收到的报错，多半是重复触发被拒：不能把这一轮失败掉。
        if (_responseActive) return;
        _failPending('语音服务出错');
      case SpeechStarted():
      case SpeechStopped():
      case UserHeard():
      case AmbientTranscript():
      case UnknownEvent():
        break;
    }
  }

  void _onToolCall(String callId, String name, Map<String, Object?> arguments) {
    if (callId.isEmpty || name.isEmpty) return;
    _turnHadToolCall = true;
    linaLog('chat', '教练调用工具：$name');
    unawaited(() async {
      Map<String, Object?> result;
      try {
        result = await onToolCall(name, arguments);
      } catch (_) {
        result = {'ok': false, 'reason': '没有保存成功'};
      }
      if (_disposed || _session == null) return;
      _session!.createItem(type: 'function_call_output', callId: callId, output: result);
      // 发起调用的那条回复还没结束：结果先静默写回，done 后补触发。
      if (_responseActive) {
        _pendingToolTrigger = true;
      } else {
        _session!.responseCreate();
      }
    }());
  }

  void _onResponseDone(String status) {
    _responseActive = false;
    _reply.write(_segment.toString());
    _segment.clear();
    if (status == 'cancelled') {
      _failPending('回复被取消');
      return;
    }
    if (_pendingToolTrigger) {
      // 工具结果已写回：触发基于结果的回答，这一轮还没完。
      _pendingToolTrigger = false;
      _session?.responseCreate();
      return;
    }
    final hadTool = _turnHadToolCall;
    _turnHadToolCall = false;
    // 这条回复只是发起了工具调用，没有文字：等结果回传后的下一轮再完成。
    if (hadTool && _reply.isEmpty) return;

    final pending = _pending;
    _pending = null;
    _speakTo = null;
    if (pending == null || pending.isCompleted) return;
    final text = stripStageCues(_reply.toString());
    if (text.isEmpty) {
      pending.completeError(const FormatException('教练没有返回内容'));
    } else {
      pending.complete(text);
    }
  }

  void _onLinkLost(RealtimeSession session) {
    if (!identical(_session, session)) return;
    _failPending('连接已断开');
    _resetConnection();
  }

  void _failPending(String message) {
    final pending = _pending;
    _pending = null;
    _speakTo = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(Exception(message));
    }
  }

  void _resetConnection() {
    _connected = false;
    unawaited(_sub?.cancel());
    _sub = null;
    _reply.clear();
    _segment.clear();
    _responseActive = false;
    final session = _session;
    _session = null;
    if (session != null) {
      unawaited(session.close().catchError((Object _) {}));
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _connected = false;
    _failPending('已关闭');
    _resetConnection();
  }
}
```

- [ ] **Step 4: 接上页面**

`lib/pages/coach/ai_coach_page.dart`：
- 第 25 行改成 `import '../../voice/realtime/realtime_chat_client.dart';`，第 26 行改成 `import '../../voice/realtime/realtime_bridge.dart';`
- 第 61 行注释改成 `/// 创建对话客户端。默认连真实服务；测试传入假的。`，第 62 行 `final NuiChatClient Function({` 改成 `final RealtimeChatClient Function({`
- 第 120 行 `NuiChatClient? _clientInstance;` → `RealtimeChatClient? _clientInstance;`，第 121 行 `Future<NuiChatClient>? _clientFuture;` → `Future<RealtimeChatClient>? _clientFuture;`
- 第 272 行 `Future<NuiChatClient> _getClient()` → `Future<RealtimeChatClient> _getClient()`，第 284 行同样改 `_buildClient` 的返回类型
- 第 304 行改成 `final voice = AiCoachPage.clientVoice(coachVoiceDefault);`
- 第 313 行 `: NuiChatClient(` 改成 `: RealtimeChatClient(`

- [ ] **Step 5: 运行确认通过**

Run: `flutter test test/voice/realtime_chat_client_test.dart test/coach/ai_coach_page_test.dart`
Expected: PASS。

Run: `dart analyze lib/voice/realtime/realtime_chat_client.dart lib/pages/coach/ai_coach_page.dart test/voice/realtime_chat_client_test.dart test/coach/ai_coach_page_test.dart`
Expected: No issues found.

---

### Task 9: 真机验收

**Files:**
- 无代码改动。只装包、让用户操作、读日志。

**Interfaces:**
- Consumes: Task 1–8 的全部成果。
- Produces: 设计文档验收表逐项有结论；不通过的项目回到对应的 Task 修。SDK 此时还在仓库里，出问题能对照旧实现。

- [ ] **Step 1: 装包**

先问用户是否方便、现在没有通话或训练在进行，再执行：

```bash
adb -s R5CY41X5AXR install -r build/app/outputs/flutter-apk/app-debug.apk
```

- [ ] **Step 2: 清日志，请用户按表操作**

```bash
adb -s R5CY41X5AXR logcat -c
```

把下面的表发给用户，请他外放打一通电话，每项做 2–3 遍。期间不操作手机屏幕，只读日志。

| 项目 | 用户怎么做 | 通过标准 |
|---|---|---|
| 句中打断 | Lina 说到一半时直接插话 | 她 1 秒内停下；回应用户新说的话，不复述刚才说过的 |
| 接话“嗯” | Lina 说话时“嗯”一声 | 她不停、不重新回复 |
| 停顿再继续 | 说到一半停 2 秒再说 | 她等用户说完，不抢话 |
| 收音 | 打断瞬间看转写 | 没有卡顿；转写是中文，没有乱码 |
| 工具回归 | 报数、改时间、说“记住我喜欢晚上练”、说再见 | 各自照常；挂断正常 |
| 训练页 | 进一个动作的训练 | 教练开场、报数、纠错、强制暂停都正常 |
| AI 指导页 | 文字问一句、按住说一句 | 都有回复；语音回复能播出来 |

- [ ] **Step 3: 读日志**

```bash
adb -s R5CY41X5AXR logcat -d | grep -E "Lina\]\[(call|train|chat)\]|实时会话|重连|服务端报错|未识别" | tail -150
```

逐项对照：

- **句中打断**：应有 `speech_started` 之后紧跟字幕；日志里不该有 `response.cancel`（用户打断由服务端取消，App 不发）。
- **接话“嗯”**：有 `speech_stopped`（`turn_invalid`）或环境音转写，之后没有新的 `response.created`。
- **收音**：没有 `AudioOutputUnitStart failed` / `AudioUnitError`。
- **工具回归**：有 `教练调用工具：<名字>`，没有 `服务端报错`。
- **对话页**：每次提问一条 `response.create`，没有 `超时` / `TimeoutException`。
- 任何 `invalid_request_error` 都记下完整那一条（尤其 `max_output_tokens`、`voice`、`instructions` 相关的）：连接不断，但说明某个字段服务端不接受，回到对应 Task 改。

- [ ] **Step 4: 汇报**

按验收表逐项给结论：通过 / 不通过 + 日志依据。不通过的项写清现象、日志、怀疑的 Task。每项做 2–3 遍都稳定才算通过。做完进入 Task 10 清理。不做任何提交。

---

### Task 10: 删除 NUI SDK 及其测试

**Files:**
- Delete（移出仓库）: `packages/lina_realtime_nui/`、`lib/voice/realtime/nui_realtime_bridge.dart`、`lib/voice/realtime/nui_chat_client.dart`
- Delete: `test/voice/nui_realtime_bridge_test.dart`、`test/voice/nui_chat_client_test.dart`、`test/voice/fake_nui_gateway.dart`
- Modify: `pubspec.yaml:72-74`、`android/build.gradle.kts:7-9`、`test/home/exercise_detail_page_test.dart:45-51`
- Modify（注释）: `lib/coach/coach_runtime.dart:81`、`lib/call/call_session.dart:184`
- 自动重新生成: `pubspec.lock`、`ios/Podfile.lock`、`ios/Runner/GeneratedPluginRegistrant.m`、`android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java`、`.flutter-plugins-dependencies`

**Interfaces:**
- Consumes: Task 9 真机验收全部通过；Task 6–8 之后 `lib/` 里已经没有地方引用 NUI。
- Produces: 仓库里不再有 `lina_realtime_nui` 依赖；全量测试和静态检查通过。

- [ ] **Step 1: 确认没有残留引用**

Run: `grep -rn "nui\|Nui\|lina_realtime_nui" lib test pubspec.yaml android/build.gradle.kts`
Expected: 只剩 `lib/voice/realtime/nui_realtime_bridge.dart`、`nui_chat_client.dart`、`test/voice/nui_realtime_bridge_test.dart`、`nui_chat_client_test.dart`、`test/voice/fake_nui_gateway.dart`、`pubspec.yaml:72-74`、`android/build.gradle.kts:7-9`、`test/home/exercise_detail_page_test.dart` 这几处。

如果别的文件还引用 `NuiRealtimeBridge` / `NuiChatClient` / `fake_nui_gateway`，先回到对应的 Task 补上，再继续。

- [ ] **Step 2: 把 SDK 相关文件移出仓库（不是直接删）**

这些文件目前没纳入 git，`rm` 掉就找不回来。先移到仓库外备份，用户确认新版稳定后自己删：

```bash
mkdir -p ~/lina-nui-sdk-backup-2026-11-30 \
  && mv packages/lina_realtime_nui ~/lina-nui-sdk-backup-2026-11-30/ \
  && mv lib/voice/realtime/nui_realtime_bridge.dart lib/voice/realtime/nui_chat_client.dart ~/lina-nui-sdk-backup-2026-11-30/ \
  && mv test/voice/nui_realtime_bridge_test.dart test/voice/nui_chat_client_test.dart test/voice/fake_nui_gateway.dart ~/lina-nui-sdk-backup-2026-11-30/
```

移完告诉用户备份在 `~/lina-nui-sdk-backup-2026-11-30/`。

- [ ] **Step 3: 去掉依赖声明**

`pubspec.yaml` 第 72–74 行删掉：

```yaml
  # ── 百炼 NUI SDK 实时语音（端侧 AEC 全双工，训练/通话的语音桥底层）──────────
  lina_realtime_nui:
    path: packages/lina_realtime_nui
```

`android/build.gradle.kts` 第 7–9 行删掉：

```kotlin
        // NUI 插件的本地 SDK AAR 以 flatDir 模块依赖传递到宿主，宿主也要能解析。
        flatDir { dirs(rootProject.file("../packages/lina_realtime_nui/android/libs")) }
```

`test/home/exercise_detail_page_test.dart` 第 45–51 行删掉：

```dart
    messenger.setMockMethodCallHandler(
      const MethodChannel('lina_realtime_nui'),
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('lina_realtime_nui/events'),
      (call) async => null,
    );
```

- [ ] **Step 4: 改掉过时的注释**

`lib/coach/coach_runtime.dart` 第 81 行 `// 16kHz 16bit 单声道，逐帧推给 SDK。` 改成 `// 16kHz 16bit 单声道，逐帧推给实时会话。`

`lib/call/call_session.dart` 第 184 行 `/// 外放/听筒切换。端侧 AEC 全双工下两种路由都随时可以打断她，` 改成 `/// 外放/听筒切换。系统回声消除的全双工下两种路由都随时可以打断她，`

- [ ] **Step 5: 重新解析依赖**

Run: `flutter pub get`
Expected: 成功；`git status --short` 里 `pubspec.lock`、`ios/Runner/GeneratedPluginRegistrant.m`、`android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java` 被重新生成（不再含 `lina_realtime_nui`）。

Run: `cd ios && pod install && cd ..`
Expected: 成功；`grep -c "lina_realtime_nui" ios/Podfile.lock` 输出 `0`。（`pod install` 要联网拉 spec 仓库，慢的话耐心等；失败就把它告诉用户，不要改 Podfile 绕过。）

- [ ] **Step 6: 全量验证**

Run: `grep -rn "nui\|Nui\|lina_realtime_nui" lib test pubspec.yaml pubspec.lock android/build.gradle.kts ios/Podfile.lock`
Expected: 没有输出。

Run: `flutter test`
Expected: 全部通过。

Run: `dart analyze`
Expected: `No issues found!`

Run: `flutter build apk --debug`
Expected: `✓ Built build/app/outputs/flutter-apk/app-debug.apk`。

---
