import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_dotenv/flutter_dotenv.dart';

import '../utils/app_logger.dart';

class LiNaApiConfig {
  const LiNaApiConfig._();

  static const timeout = Duration(seconds: 10);

  static String get baseUrl => dotenv.get('LINA_API_BASE_URL');
}

class LiNaRequestException implements Exception {
  const LiNaRequestException(this.message, {this.code});

  final String message;
  final int? code;

  @override
  String toString() => message;
}

class LiNaSessionExpiredException extends LiNaRequestException {
  const LiNaSessionExpiredException()
    : super(_sessionExpiredMessage, code: 401);
}

const _sessionExpiredMessage = '无效的会话，或者会话已过期，请重新登录。';

class LiNaApiClient {
  LiNaApiClient({HttpClient? httpClient, String? baseUrl})
    : _httpClient = httpClient ?? HttpClient(),
      _baseUrl = baseUrl ?? LiNaApiConfig.baseUrl;

  static final instance = LiNaApiClient();

  final HttpClient _httpClient;
  final String _baseUrl;

  String? authToken;

  /// 会话过期（401）时的全局回调，由 App 根节点注册。
  /// 客户端只负责通知，清会话和跳登录页由 UI 层处理。
  void Function()? onSessionExpired;

  // 这些文案会直接弹给用户看，不写状态码和“系统资源”这类技术词；
  // 状态码记在异常的 code 和日志里。
  static const _errorCode = {
    401: '登录状态失效，请重新登录',
    403: '当前操作没有权限',
    404: '内容不存在或已被删除',
  };

  static const _defaultErrorMessage = '系统未知错误，请反馈给管理员';
  static const _sensitiveRequestFields = {
    'authorization',
    'captcha',
    'code',
    'confirmpassword',
    'newpassword',
    'oldpassword',
    'password',
    'smscode',
    'token',
    'uuid',
    // 记忆、伤病、问卷、身体数据：健康类隐私，不进日志（键名统一小写比较）。
    'preferences',
    'bodystatus',
    'summaries',
    'history',
    'tombstones',
    'injurycodes',
    'statuscodes',
    'conditioncode',
    'currentweightkg',
    'targetweightkg',
    'bodytypecode',
    'targetbodytypecode',
    'weightkg',
    'bodyfatpct',
    'goalnote',
  };
  static const _sensitiveResponseFields = {
    'accesstoken',
    'authorization',
    'captcha',
    'img',
    'password',
    'refreshtoken',
    'token',
    // 记忆、伤病、问卷、身体数据：健康类隐私，不进日志（键名统一小写比较）。
    'preferences',
    'bodystatus',
    'summaries',
    'history',
    'tombstones',
    'injurycodes',
    'statuscodes',
    'conditioncode',
    'currentweightkg',
    'targetweightkg',
    'bodytypecode',
    'targetbodytypecode',
    'weightkg',
    'bodyfatpct',
    'goalnote',
  };

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, Object?>? queryParameters,
    bool useToken = true,
    Duration? timeout,
  }) {
    return _request(
      'GET',
      path,
      queryParameters: queryParameters,
      useToken: useToken,
      timeout: timeout,
    );
  }

  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, Object?>? data,
    bool useToken = true,
  }) {
    return _request('POST', path, data: data, useToken: useToken);
  }

  Future<Map<String, dynamic>> put(String path, {Map<String, Object?>? data}) {
    return _request('PUT', path, data: data);
  }

  Future<Map<String, dynamic>> delete(String path) {
    return _request('DELETE', path);
  }

  Future<Map<String, dynamic>> upload(
    String path, {
    required String name,
    required String filePath,
  }) async {
    final requestToken = authToken;
    final stopwatch = Stopwatch()..start();
    try {
      final uri = _resolve(path);
      final requestName = 'POST ${uri.path}';
      AppLogger.debug('$requestName 上传请求开始');
      final request = await _httpClient
          .postUrl(uri)
          .timeout(LiNaApiConfig.timeout);
      final boundary =
          '----flutter_lina_${DateTime.now().microsecondsSinceEpoch}';
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );
      _setTokenHeader(request, requestToken);

      final file = File(filePath);
      final fileName = file.uri.pathSegments.isNotEmpty
          ? file.uri.pathSegments.last
          : 'avatar';
      final bytes = await file.readAsBytes();
      AppLogger.debug(
        '$requestName 请求体: ${_formatPayloadForLog({'field': name, 'fileName': fileName, 'contentLength': bytes.length, 'content': '[二进制内容已省略]'}, _sensitiveRequestFields)}',
      );
      final body = BytesBuilder();
      body.add(utf8.encode('--$boundary\r\n'));
      body.add(
        utf8.encode(
          'Content-Disposition: form-data; name="$name"; filename="$fileName"\r\n'
          'Content-Type: application/octet-stream\r\n\r\n',
        ),
      );
      body.add(bytes);
      body.add(utf8.encode('\r\n--$boundary--\r\n'));
      request.add(body.toBytes());

      final response = await _decode(
        await request.close().timeout(LiNaApiConfig.timeout),
        requestName: requestName,
        requestToken: requestToken,
      );
      AppLogger.info('$requestName 上传完成，耗时 ${stopwatch.elapsedMilliseconds}ms');
      return response;
    } catch (error, stackTrace) {
      final normalizedError = _normalizeError(error);
      AppLogger.error(
        'POST $path 上传失败，耗时 ${stopwatch.elapsedMilliseconds}ms'
        '${identical(error, normalizedError) ? '' : '（原始错误：$error）'}',
        error: normalizedError,
        stackTrace: stackTrace,
      );
      throw normalizedError;
    }
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, Object?>? queryParameters,
    Map<String, Object?>? data,
    bool useToken = true,
    Duration? timeout,
  }) async {
    final requestTimeout = timeout ?? LiNaApiConfig.timeout;
    final requestToken = authToken;
    final stopwatch = Stopwatch()..start();
    try {
      final uri = _resolve(path, queryParameters: queryParameters);
      final requestName = '$method ${uri.path}';
      AppLogger.debug('$requestName 请求开始');
      if (queryParameters != null && queryParameters.isNotEmpty) {
        AppLogger.debug(
          '$requestName 请求参数: '
          '${_formatPayloadForLog(queryParameters, _sensitiveRequestFields)}',
        );
      }
      AppLogger.debug(
        '$requestName 请求体: '
        '${_isTrainingRecord(requestName) ? '[训练明细省略]' : _formatPayloadForLog(data, _sensitiveRequestFields)}',
      );
      final request = await _httpClient
          .openUrl(method, uri)
          .timeout(requestTimeout);
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.acceptHeader, ContentType.json.mimeType);
      if (useToken) {
        _setTokenHeader(request, requestToken);
      }
      if (data != null) {
        // 统一用 UTF-8 字节写入：HttpClientRequest.write 在 Content-Type 未带
        // charset 时会按 latin1 编码，昵称/训练目标等中文会抛 Contains invalid characters。
        final body = utf8.encode(jsonEncode(data));
        request.contentLength = body.length;
        request.add(body);
      }

      final response = await _decode(
        await request.close().timeout(requestTimeout),
        requestName: requestName,
        requestToken: requestToken,
        notifySessionExpired: useToken,
      );
      AppLogger.info('$requestName 请求完成，耗时 ${stopwatch.elapsedMilliseconds}ms');
      return response;
    } catch (error, stackTrace) {
      final normalizedError = _normalizeError(error);
      AppLogger.error(
        '$method $path 请求失败，耗时 ${stopwatch.elapsedMilliseconds}ms'
        '${identical(error, normalizedError) ? '' : '（原始错误：$error）'}',
        error: normalizedError,
        stackTrace: stackTrace,
      );
      throw normalizedError;
    }
  }

  Uri _resolve(String path, {Map<String, Object?>? queryParameters}) {
    final uri = Uri.tryParse(path);
    final resolvedUri = uri?.hasScheme == true
        ? uri!
        : Uri.parse(
            _baseUrl.endsWith('/') ? _baseUrl : '$_baseUrl/',
          ).resolve(path.startsWith('/') ? path.substring(1) : path);
    final query = _tansParams(queryParameters);
    if (query.isEmpty) {
      return resolvedUri;
    }

    return resolvedUri.replace(
      query: [
        resolvedUri.query,
        query,
      ].where((part) => part.isNotEmpty).join('&'),
    );
  }

  Future<Map<String, dynamic>> _decode(
    HttpClientResponse response, {
    required String requestName,
    required String? requestToken,
    bool notifySessionExpired = true,
  }) async {
    final body = await utf8.decodeStream(response);
    AppLogger.debug(
      '$requestName 响应体（HTTP ${response.statusCode}）: '
      '${_isTrainingRecord(requestName) ? '[训练明细省略]' : _formatResponseForLog(body)}',
    );
    if (response.statusCode == 401) {
      _expireSession(notify: notifySessionExpired && requestToken == authToken);
      throw const LiNaSessionExpiredException();
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw LiNaRequestException(
        _httpMessage(response.statusCode),
        code: response.statusCode,
      );
    }

    final decoded = body.isEmpty ? <String, dynamic>{} : jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('接口返回值不是 JSON 对象');
    }

    final code = _readBusinessCode(decoded);
    final message =
        _errorCode[code] ?? decoded['msg']?.toString() ?? _defaultErrorMessage;
    if (code == 401 || message == _sessionExpiredMessage) {
      _expireSession(notify: notifySessionExpired && requestToken == authToken);
      throw const LiNaSessionExpiredException();
    }
    if (code == 500) {
      throw LiNaRequestException(message, code: code);
    }
    if (code != 200) {
      throw LiNaRequestException(message, code: code);
    }

    return decoded;
  }

  /// HTTP 状态码 → 给用户看的一句话。404 多半是后端这个接口还没上线。
  static String _httpMessage(int status) {
    if (status == HttpStatus.notFound) return '这个功能服务器还没准备好，稍后再试';
    if (status >= 500) return '服务器出了点问题，稍后再试';
    return '服务暂时不可用，稍后再试';
  }

  /// 清掉内存里的 token，并通知 UI 层回登录页。
  /// 登录 / 注册这类未携带 token 的请求（notify=false）只抛异常，不影响已有会话。
  /// 本来就没有 token 的请求收到 401 也不跳转，避免登录页被误判为会话过期。
  void _expireSession({required bool notify}) {
    if (!notify) {
      return;
    }
    final hadToken = authToken != null && authToken!.isNotEmpty;
    authToken = null;
    if (hadToken) {
      onSessionExpired?.call();
    }
  }

  int _readBusinessCode(Map<String, dynamic> data) {
    final rawCode = data['code'];
    if (rawCode == null) {
      return 200;
    }
    if (rawCode is int) {
      return rawCode;
    }

    return int.tryParse(rawCode.toString()) ?? 200;
  }

  String _tansParams(Map<String, Object?>? params) {
    if (params == null || params.isEmpty) {
      return '';
    }

    final result = StringBuffer();
    for (final entry in params.entries) {
      final value = entry.value;
      if (!_hasQueryValue(value)) {
        continue;
      }

      if (value is Map) {
        for (final child in value.entries) {
          if (!_hasQueryValue(child.value)) {
            continue;
          }
          result
            ..write(Uri.encodeQueryComponent('${entry.key}[${child.key}]'))
            ..write('=')
            ..write(Uri.encodeQueryComponent(child.value.toString()))
            ..write('&');
        }
      } else {
        result
          ..write(Uri.encodeQueryComponent(entry.key))
          ..write('=')
          ..write(Uri.encodeQueryComponent(value.toString()))
          ..write('&');
      }
    }

    final query = result.toString();
    return query.endsWith('&') ? query.substring(0, query.length - 1) : query;
  }

  bool _hasQueryValue(Object? value) {
    return value != null && value.toString().isNotEmpty;
  }

  bool _isTrainingRecord(String request) =>
      request.contains('/api/v1/session/') ||
      request.contains('/api/v1/reports');

  String _formatResponseForLog(String body) {
    if (body.isEmpty) {
      return '<空响应>';
    }

    try {
      return _formatPayloadForLog(jsonDecode(body), _sensitiveResponseFields);
    } on FormatException {
      return '<非 JSON 响应，长度 ${body.length}>';
    }
  }

  /// 测试用：按日志同样的规则脱敏。
  @visibleForTesting
  String redactForLog(Object? payload, {bool response = false}) =>
      _formatPayloadForLog(
        payload,
        response ? _sensitiveResponseFields : _sensitiveRequestFields,
      );

  String _formatPayloadForLog(Object? payload, Set<String> sensitiveFields) {
    if (payload == null) {
      return '<空>';
    }

    return jsonEncode(_redactPayload(payload, sensitiveFields));
  }

  Object? _redactPayload(Object? value, Set<String> sensitiveFields) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key.toString():
              sensitiveFields.contains(entry.key.toString().toLowerCase())
              ? '[已脱敏]'
              : _redactPayload(entry.value, sensitiveFields),
      };
    }
    if (value is Iterable) {
      return value
          .map((item) => _redactPayload(item, sensitiveFields))
          .toList(growable: false);
    }

    return value;
  }

  Object _normalizeError(Object error) {
    if (error is LiNaRequestException) {
      return error;
    }
    if (error is TimeoutException) {
      return const LiNaRequestException('网络有点慢，请稍后再试');
    }
    if (error is SocketException) {
      return const LiNaRequestException('连不上服务器，请检查网络');
    }
    if (error is HttpException) {
      return LiNaRequestException(error.message);
    }

    return error;
  }

  void _setTokenHeader(HttpClientRequest request, String? token) {
    if (token != authToken) {
      request.abort();
      throw const LiNaRequestException('登录会话已切换');
    }
    if (token == null || token.isEmpty) {
      return;
    }
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }
}
