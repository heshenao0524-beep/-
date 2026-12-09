import 'dart:async';

import '../../models/qwen_live_credential.dart';
import '../../utils/lina_log.dart';

/// 握手超时：服务端或网络没响应时不能一直挂着。
const liveConnectTimeout = Duration(seconds: 10);

/// 心跳间隔：空闲时靠 ping 保活，免得中间设备悄悄断连。
const livePingInterval = Duration(seconds: 20);

/// 握手是不是被服务端以凭证问题拒绝（401/403，dart:io 报 “was not upgraded to websocket”）。
bool isCredentialRejection(Object error) {
  if (error is TimeoutException) return false;
  final text = error.toString().toLowerCase();
  return text.contains('not upgraded to websocket') ||
      // 状态码要成词匹配，免得把端口号、地址里的 401/403 当成凭证被拒。
      RegExp(r'(?<!\d)40[13](?!\d)').hasMatch(text) ||
      text.contains('unauthorized') ||
      text.contains('forbidden');
}

/// 握手阶段千问网关偶发瞬态内部错误（`server_error: An internal error has occurred, please try again later.`）。
bool isTransientHandshakeError(Object error) {
  if (error is TimeoutException) return false;
  final text = error.toString().toLowerCase();
  return text.contains('an internal error has occurred') ||
      text.contains('please try again later');
}

/// 取凭证、建连；握手被拒绝时强制刷新一次凭证再试一次（缓存的凭证可能已被后台作废）；
/// 网关握手瞬态内部错误时稍作退避原凭证重试一次。
/// 超时不重试。超时后才建成的连接交给 [onLate] 关掉，免得泄漏。
Future<T> connectWithCredentialRetry<T>({
  required Future<QwenLiveCredential> Function({bool forceRefresh}) fetch,
  required Future<T> Function(QwenLiveCredential credential) open,
  Duration timeout = liveConnectTimeout,
  void Function(T late)? onLate,
}) async {
  Future<T> attempt(bool forceRefresh) async {
    final QwenLiveCredential credential;
    try {
      credential = await fetch(forceRefresh: forceRefresh);
      // 只记剩余有效期，不记凭证本身。
      linaLog('net', '语音凭证可用，剩余 ${credential.remainingSeconds} 秒');
    } catch (e) {
      linaLog('net', '取语音凭证失败：${e.runtimeType}: $e');
      rethrow;
    }
    final future = open(credential);
    try {
      return await future.timeout(timeout);
    } on TimeoutException {
      if (onLate != null) {
        unawaited(future.then(onLate, onError: (Object _) {}));
      } else {
        unawaited(future.then((_) {}, onError: (Object _) {}));
      }
      rethrow;
    }
  }

  try {
    return await attempt(false);
  } catch (e) {
    if (isCredentialRejection(e)) {
      linaLog('net', '语音凭证被拒绝，刷新后重试一次');
      try {
        return await attempt(true);
      } catch (e2) {
        linaLog('net', '语音服务连接失败：${e2.runtimeType}: $e2');
        rethrow;
      }
    }
    if (!isTransientHandshakeError(e)) {
      linaLog('net', '语音服务连接失败：${e.runtimeType}: $e');
      rethrow;
    }
    Object lastError = e;
    for (final delayMs in const [350, 800]) {
      linaLog('net', '语音网关握手瞬态异常，${delayMs}ms后重试');
      await Future<void>.delayed(Duration(milliseconds: delayMs));
      try {
        return await attempt(false);
      } catch (eNext) {
        lastError = eNext;
        if (!isTransientHandshakeError(eNext)) break;
      }
    }
    linaLog('net', '语音服务连接失败：${lastError.runtimeType}: $lastError');
    Error.throwWithStackTrace(lastError, StackTrace.current);
  }
}