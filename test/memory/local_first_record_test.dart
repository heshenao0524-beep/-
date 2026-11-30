import 'package:flutter_lina/memory/local_first_record.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late MemoryKeyValueStore kv;

  setUp(() => kv = MemoryKeyValueStore());

  LocalFirstRecord<int> record({
    Future<int?> Function()? fetch,
    Future<void> Function(int)? push,
  }) => LocalFirstRecord<int>(
    key: () => 'k',
    fromJson: (json) => json['v'] as int,
    toJson: (value) => {'v': value},
    fetch: fetch ?? () async => null,
    push: push ?? (_) async {},
    tag: 'test',
    store: () => kv,
  );

  test('the server value wins and a copy is kept locally', () async {
    await kv.write('k', '{"v":1}');
    final r = record(fetch: () async => 2);
    expect(await r.load(), 2);
    expect(kv.data['k'], '{"v":2}');
  });

  test('the local copy is used when the server cannot be reached', () async {
    await kv.write('k', '{"v":1}');
    final r = record(fetch: () async => throw StateError('接口没上线'));
    expect(await r.load(), 1);
    expect(kv.data['k'], '{"v":1}');
  });

  test('the local copy is kept when the server has no record', () async {
    await kv.write('k', '{"v":1}');
    expect(await record().load(), 1);
    expect(kv.data['k'], '{"v":1}');
  });

  test('nothing stored anywhere reads as missing', () async {
    expect(await record().load(), isNull);
  });

  test('a corrupt local copy reads as missing', () async {
    await kv.write('k', '{oops');
    expect(await record().load(), isNull);
  });

  test('save is local first: a failed push does not lose the value', () async {
    final r = record(push: (_) async => throw StateError('404'));
    await r.save(3);
    expect(kv.data['k'], '{"v":3}');
  });

  test('save pushes the value to the server', () async {
    int? pushed;
    final r = record(push: (v) async => pushed = v);
    await r.save(4);
    expect(pushed, 4);
  });
}
