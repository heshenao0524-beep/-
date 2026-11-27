import 'package:flutter/services.dart';

import '../utils/lina_log.dart';

/// 来电响铃。应用内来电弹窗和电话页接通前用。
///
/// 抽成接口是为了测试不碰原生；真实实现走 `lina/system_settings` 通道，
/// 用手机当前的来电铃声，按铃声音量循环播放。
abstract interface class Ringer {
  Future<void> start();
  Future<void> stop();

  /// 主动打电话、接通前的回铃音。
  Future<void> startRingback();
  Future<void> stopRingback();

  /// 挂断时的“嘟嘟嘟”。
  Future<void> hangUp();

  /// 通话中切外放（true）或听筒（false）。返回是否切成功。
  Future<bool> setSpeaker(bool on);
}

class SystemRinger implements Ringer {
  const SystemRinger();

  static const _channel = MethodChannel('lina/system_settings');

  @override
  Future<void> start() async {
    try {
      final ok = await _channel.invokeMethod<bool>('startRingtone');
      linaLog('remind', ok == true ? '开始响铃' : '响铃失败：拿不到系统铃声');
    } catch (e) {
      linaLog('remind', '响铃失败：$e');
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stopRingtone');
    } catch (_) {}
  }

  @override
  Future<void> startRingback() async {
    try {
      await _channel.invokeMethod<bool>('startRingback');
    } catch (_) {}
  }

  @override
  Future<void> stopRingback() async {
    try {
      await _channel.invokeMethod<void>('stopRingback');
    } catch (_) {}
  }

  @override
  Future<void> hangUp() async {
    try {
      await _channel.invokeMethod<bool>('playHangUp');
    } catch (_) {}
  }

  @override
  Future<bool> setSpeaker(bool on) async {
    try {
      final ok = await _channel.invokeMethod<bool>('setSpeakerphone', {
        'on': on,
      });
      linaLog('call', '${on ? '外放' : '听筒'}${ok == true ? '' : '切换失败'}');
      return ok == true;
    } catch (e) {
      linaLog('call', '切换外放失败：$e');
      return false;
    }
  }
}

/// 什么都不响。测试和不支持的平台用。
class SilentRinger implements Ringer {
  const SilentRinger();
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> startRingback() async {}
  @override
  Future<void> stopRingback() async {}
  @override
  Future<void> hangUp() async {}
  @override
  Future<bool> setSpeaker(bool on) async => true;
}
