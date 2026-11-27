import '../network/lina_api_client.dart';

/// 把后台返回的媒体路径拼成可访问地址。
///
/// 后端经常只返回 `profile/upload/...` 这类相对路径，这里统一拼上
/// `LINA_API_BASE_URL`；已经是 `http/https` 的绝对地址原样返回。
String resolveMediaUrl(String? raw, {String? baseUrl}) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return '';

  final uri = Uri.tryParse(value);
  if (uri != null && uri.hasScheme) {
    return value;
  }

  final base = (baseUrl ?? LiNaApiConfig.baseUrl).trim();
  if (base.isEmpty) return value;
  final normalized = base.endsWith('/')
      ? base.substring(0, base.length - 1)
      : base;

  if (value.startsWith('//')) {
    final scheme = Uri.tryParse(normalized)?.scheme ?? 'http';
    return '$scheme:$value';
  }
  return value.startsWith('/') ? '$normalized$value' : '$normalized/$value';
}
