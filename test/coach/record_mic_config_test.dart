import 'package:flutter/services.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/voice/audio_route.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('录音进通话模式，但不写死外放：戴耳机时不能把声音拽回手机', () {
    final android = RecordMicInput.config.androidConfig;

    expect(android.audioManagerMode, AudioManagerMode.modeInCommunication);
    expect(
      android.speakerphone,
      isFalse,
      reason: '走耳机还是外放由 AudioRouteControl 按有没有耳机自动选',
    );
  });

  test('音源用语音通话模式，开系统回声消除和降噪', () {
    final cfg = RecordMicInput.config;
    final android = cfg.androidConfig;

    expect(android.audioSource, AndroidAudioSource.voiceCommunication);
    expect(cfg.echoCancel, isTrue);
    expect(cfg.noiseSuppress, isTrue);
    // iOS：没耳机走扬声器，有蓝牙耳机走耳机（含耳机麦克风）。
    expect(
      cfg.iosConfig.categoryOptions,
      containsAll([
        IosAudioCategoryOption.defaultToSpeaker,
        IosAudioCategoryOption.allowBluetooth,
        IosAudioCategoryOption.allowBluetoothA2DP,
      ]),
    );
  });

  test('训练带练录音保持系统普通媒体模式（MODE_NORMAL），走纯净语音识别源且不挂硬件 VoIP AEC 以免污染外放音质', () {
    final cfg = RecordMicInput.mediaConfig;
    final android = cfg.androidConfig;

    expect(android.audioManagerMode, AudioManagerMode.modeNormal);
    expect(android.audioSource, AndroidAudioSource.voiceRecognition);
    expect(android.speakerphone, isFalse);
    expect(cfg.audioInterruption, AudioInterruptionMode.none);
    expect(cfg.echoCancel, isFalse);
    expect(cfg.noiseSuppress, isFalse);
  });

  group('SystemAudioRoute 原生通道', () {
    const channel = MethodChannel('lina/audio_route');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];

    setUp(calls.clear);
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('开始时返回当前路由，结束时交还系统', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'start' ? 'headset' : null;
      });
      final route = SystemAudioRoute();
      expect(await route.start((_) {}), AudioOutputRoute.headset);
      await route.stop();
      expect(calls, ['start', 'stop']);
    });

    test('中途插拔耳机：原生回调转成路由变化', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => 'speaker');
      final seen = <AudioOutputRoute>[];
      final route = SystemAudioRoute();
      expect(await route.start(seen.add), AudioOutputRoute.speaker);

      await messenger.handlePlatformMessage(
        'lina/audio_route',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('changed', 'headset'),
        ),
        (_) {},
      );
      expect(seen, [AudioOutputRoute.headset]);
      await route.stop();
    });

    test('平台没有实现（测试 / 桌面）：返回不确定，不抛异常', () async {
      final route = SystemAudioRoute();
      expect(await route.start((_) {}), AudioOutputRoute.unknown);
      await route.stop();
    });

    test('训练模式向原生通道传递 voiceCommunication=false，电话模式默认传 true', () async {
      final startArgs = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'start') startArgs.add(call.arguments);
        return 'speaker';
      });
      final trainRoute = SystemAudioRoute(voiceCommunication: false);
      expect(await trainRoute.start((_) {}), AudioOutputRoute.speaker);
      await trainRoute.stop();

      final callRoute = SystemAudioRoute();
      expect(await callRoute.start((_) {}), AudioOutputRoute.speaker);
      await callRoute.stop();

      expect(startArgs, [
        {'voiceCommunication': false},
        {'voiceCommunication': true},
      ]);
    });

    test('无法识别的值按不确定处理', () {
      expect(SystemAudioRoute.parse('receiver'), AudioOutputRoute.unknown);
      expect(SystemAudioRoute.parse(null), AudioOutputRoute.unknown);
    });
  });
}
