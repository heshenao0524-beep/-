import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/memory/memory_provider.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/v1/lina_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late MemoryKeyValueStore kv;

  setUp(() {
    kv = MemoryKeyValueStore();
    MemoryProvider.useStoreForTesting(LocalMemoryStore(kv));
  });

  tearDown(MemoryProvider.clearTestOverrides);

  test(
    'the same user gets the same service, so every entrance shares one cache',
    () {
      expect(
        identical(MemoryProvider.forUser('u1'), MemoryProvider.forUser('u1')),
        isTrue,
      );
    },
  );

  test('different users get different services', () {
    expect(
      identical(MemoryProvider.forUser('u1'), MemoryProvider.forUser('u2')),
      isFalse,
    );
  });

  test('reset drops cached services so the next user starts clean', () async {
    final a = MemoryProvider.forUser('u1');
    await a.addPreference('组中少说点');
    MemoryProvider.reset();
    final again = MemoryProvider.forUser('u1');
    expect(identical(a, again), isFalse);
    // 内容还在存储里，新服务读得到。
    expect((await again.snapshot()).preferences, ['组中少说点']);
  });

  test('after switching account the new user cannot see the old one', () async {
    await MemoryProvider.forUser('old').addPreference('旧用户的偏好');
    MemoryProvider.reset();
    final snap = await MemoryProvider.forUser('new').snapshot();
    expect(snap.preferences, isEmpty);
  });

  test('sync is off by default: no remote store is wired in', () {
    MemoryProvider.clearTestOverrides();
    expect(MemoryProvider.syncWithBackend, isFalse);
  });

  test('the sync switch can be turned on at run time and then off again', () {
    MemoryProvider.clearTestOverrides();
    MemoryProvider.setSync(true);
    expect(MemoryProvider.syncWithBackend, isTrue);
    MemoryProvider.setSync(false);
    expect(MemoryProvider.syncWithBackend, isFalse);
  });

  test('settings are local first: they come back without the server', () async {
    SharedPreferences.setMockInitialValues({});
    MemoryProvider.reset();
    await MemoryProvider.saveSettings(const LinaSettings(videoConsent: true));
    MemoryProvider.reset();
    expect(MemoryProvider.settings.videoConsent, isFalse);
    final loaded = await MemoryProvider.loadSettings();
    expect(loaded.videoConsent, isTrue);
    expect(MemoryProvider.settings.videoConsent, isTrue);
  });

  test(
    'clearing the login session resets the cached memory services',
    () async {
      SharedPreferences.setMockInitialValues({});
      dotenv.loadFromString(envString: 'LINA_API_BASE_URL=http://localhost');
      final before = MemoryProvider.forUser('u1');
      final session = AppSession()..id = 'u1';
      await session.clearLocalSession();
      expect(identical(before, MemoryProvider.forUser('u1')), isFalse);
    },
  );
}
