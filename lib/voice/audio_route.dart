import 'package:flutter/services.dart';

import '../utils/lina_log.dart';

/// Lumi 的声音此刻从哪里出来。
///
/// 健身房里大多戴耳机，在家多是手机放在两三米外外放：
/// - 有耳机（蓝牙 / 有线）时，声音和收音都走耳机，耳机麦克风离嘴近，嘈杂环境也听得清；
/// - 没有耳机时走手机扬声器外放，绝不缩回听筒。
enum AudioOutputRoute { headset, speaker, unknown }

extension AudioOutputRouteFacts on AudioOutputRoute {
  /// 写进训练提示词 `{audio_route}` 的事实。
  String get promptLabel => switch (this) {
    AudioOutputRoute.headset => '耳机（只有他自己听得到）',
    AudioOutputRoute.speaker => '手机外放（周围的人可能听得到）',
    AudioOutputRoute.unknown => '不确定',
  };

  /// 训练中途切换时，静默告诉教练的一句事实。
  String get changedFact => switch (this) {
    AudioOutputRoute.headset => '声音现在改走耳机了，只有他自己听得到',
    AudioOutputRoute.speaker => '声音现在改走手机外放了，周围的人可能听得到',
    AudioOutputRoute.unknown => '声音输出设备变了，暂时不确定是耳机还是外放',
  };
}

/// 训练和通话期间的声音路由：开始时自动选好耳机或外放，中途插拔耳机自动跟随。
///
/// 抽成接口是为了测试不碰原生通道。
abstract interface class AudioRouteControl {
  /// 开始自动路由，返回当前路由；之后设备变化时回调 [onChanged]。
  /// 必须在麦克风开启（进入通话模式）之后调用。
  Future<AudioOutputRoute> start(void Function(AudioOutputRoute route) onChanged);

  /// 结束自动路由，交还系统默认路由。
  Future<void> stop();
}

/// 什么都不做：测试与不支持的平台用。
class NoopAudioRoute implements AudioRouteControl {
  const NoopAudioRoute();

  @override
  Future<AudioOutputRoute> start(
    void Function(AudioOutputRoute route) onChanged,
  ) async => AudioOutputRoute.unknown;

  @override
  Future<void> stop() async {}
}

/// 真实实现：走 `lina/audio_route` 原生通道（安卓 MainActivity、iOS AppDelegate）。
class SystemAudioRoute implements AudioRouteControl {
  SystemAudioRoute({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('lina/audio_route');

  final MethodChannel _channel;
  void Function(AudioOutputRoute route)? _onChanged;

  static AudioOutputRoute parse(Object? value) => switch (value) {
    'headset' => AudioOutputRoute.headset,
    'speaker' => AudioOutputRoute.speaker,
    _ => AudioOutputRoute.unknown,
  };

  @override
  Future<AudioOutputRoute> start(
    void Function(AudioOutputRoute route) onChanged,
  ) async {
    _onChanged = onChanged;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'changed') return null;
      final route = parse(call.arguments);
      linaLog('audio', '声音路由变化：${route.name}');
      _onChanged?.call(route);
      return null;
    });
    try {
      final route = parse(await _channel.invokeMethod<String>('start'));
      linaLog('audio', '声音路由：${route.name}');
      return route;
    } on MissingPluginException {
      return AudioOutputRoute.unknown;
    } catch (e) {
      linaLog('audio', '声音路由设置失败：$e');
      return AudioOutputRoute.unknown;
    }
  }

  @override
  Future<void> stop() async {
    _onChanged = null;
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }
}
