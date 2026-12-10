import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:path_provider/path_provider.dart';

import '../../api/business/qwen_live_api.dart';
import '../../models/qwen_live_credential.dart';
import '../omni/coach_voice.dart';
import 'credential_retry.dart';

/// 与千问 Live 网关之间的 JSON 文本通道。抽出来是为了让协议层可以用假通道做单测。
abstract interface class LiveTransport {
  Stream<String> get messages;
  void send(String json);
  Future<void> close();
}

typedef TransportFactory =
    Future<LiveTransport> Function({
      required QwenLiveCredential credential,
      required String model,
    });

typedef WebSocketDial =
    Future<WebSocket> Function(Uri uri, String authorization);

/// USB device acceptance only. No long-lived service key in a Dart define or APK.
const useLiveDeviceToken =
    kDebugMode && bool.fromEnvironment('LINA_LIVE_DEVICE_TEST');
const liveDeviceTokenFile = 'qianwen-live-test.json';
final _temporaryToken = RegExp(r'^st-[A-Za-z0-9_.-]+$');

QwenLiveCredential parseLiveDeviceToken(String raw, int nowSeconds) {
  final value = jsonDecode(raw);
  if (value is! Map ||
      value['token'] is! String ||
      value['expires_at'] is! int ||
      !_temporaryToken.hasMatch(value['token'] as String)) {
    throw const FormatException('需要千问平台短期测试凭证');
  }
  final expires = value['expires_at'] as int;
  if (expires <= nowSeconds || expires > nowSeconds + 1860) {
    throw const FormatException('测试凭证已过期或有效期异常，请从测试机重新签发');
  }
  return QwenLiveCredential(
    model: coachRealtimeModel,
    websocketUrl: coachRealtimeUrl,
    token: value['token'] as String,
    expiresAt: expires,
  );
}

Future<QwenLiveCredential> fetchLiveCredential({
  bool forceRefresh = false,
}) async {
  if (useLiveDeviceToken && Platform.isAndroid) {
    final file = File(
      '${(await getTemporaryDirectory()).path}/$liveDeviceTokenFile',
    );
    if (!await file.exists()) throw StateError('手机未配置千问临时测试凭证');
    return parseLiveDeviceToken(
      await file.readAsString(),
      DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
  }
  return fetchQwenLiveCredential(forceRefresh: forceRefresh);
}

Future<LiveTransport> connectQwenTransport(Uri uri, String authorization, {WebSocketDial? dial}) async {
  final socket = await (dial ?? _dial)(uri, authorization);
  socket.pingInterval = livePingInterval;
  return _SocketTransport(socket);
}

Future<WebSocket> _dial(Uri uri, String authorization) => WebSocket.connect(
  uri.toString(),
  headers: {'Authorization': authorization},
);

class _SocketTransport implements LiveTransport {
  _SocketTransport(this._socket);

  final WebSocket _socket;

  @override
  Stream<String> get messages =>
      _socket.where((e) => e is String).cast<String>();

  @override
  void send(String json) => _socket.add(json);

  @override
  Future<void> close() => _socket.close();
}
