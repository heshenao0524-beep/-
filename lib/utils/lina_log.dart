import 'package:flutter/foundation.dart';

/// 真机排查用的日志。统一带 `[Lina]` 前缀，用
/// `adb logcat | grep '\[Lina\]'` 就能只看这些。
///
/// **不要传入凭证、令牌、完整地址的查询参数或用户原话以外的隐私内容。**
/// [linaLog] 会把形如密钥的串替换掉作为最后一道防线，但不能依赖它。
void linaLog(String area, String message) {
  final safe = message.replaceAll(_secret, '***');
  debugPrint('[Lina][$area] $safe');
}

final _secret = RegExp(
  r'(sk-[A-Za-z0-9._-]{8,}|st-[A-Za-z0-9._-]{8,}|Bearer\s+\S+|token=[^&\s]+)',
);
