import 'dart:async';

import 'package:flutter_lina/coach/user_data_source.dart';
import 'package:flutter_lina/coach/user_data_tools.dart';
import 'package:flutter_lina/network/lina_api_client.dart';

/// Only the HTTP boundary is faked; production schemas, adapters and handlers run.
class CoachDataFixture extends FakeDataClient {
  final rows = <String, Map<String, Object?>>{};
  final others = <String, Map<String, dynamic>>{};
  final gets = <String>[];
  int writes = 0;
  bool failWrite = false;
  String owner = 'u1';
  Future<void>? waitForRead;
  CoachDataTools session() => CoachDataTools(
    currentOwner: () => owner,
    clock: () => DateTime(2026, 12, 2),
    source: CoachDataSource(api: this),
  );
  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, Object?>? queryParameters,
    bool useToken = true,
    Duration? timeout,
  }) async {
    gets.add(path);
    await waitForRead;
    if (others.containsKey(path)) return others[path]!;
    if (path == '/app/business/bodyMetrics/mine') {
      return {'data': rows.values.toList()};
    }
    throw StateError('offline');
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, Object?>? data,
    bool useToken = true,
  }) async {
    if (failWrite || path != '/app/business/bodyMetrics/mine') {
      throw StateError('offline');
    }
    writes++;
    rows[data!['recordDate'] as String] = Map.of(data);
    return {'code': 200};
  }
}

class FakeDataClient implements LiNaApiClient {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
