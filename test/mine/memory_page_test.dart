import 'package:flutter/material.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_provider.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/v1/lina_settings.dart';
import 'package:flutter_lina/pages/mine/memory_page.dart';
import 'package:flutter_lina/pages/mine/setting_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late MemoryKeyValueStore kv;
  late MemoryService service;
  // 契约设置的假实现：避免页面走真实网络（MemoryProvider.loadSettings 的静态
  // Future 会跨测试 Zone 泄漏，导致 pumpAndSettle 永远等不到加载完成）。
  late LinaSettings contract;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MemoryProvider.clearTestOverrides();
    kv = MemoryKeyValueStore();
    MemoryProvider.useStoreForTesting(LocalMemoryStore(kv));
    service = MemoryService(store: LocalMemoryStore(kv), userId: 'u1');
    contract = const LinaSettings();
  });

  Future<void> open(WidgetTester t) async {
    t.view.physicalSize = const Size(900, 2400);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: MemoryPage(
          service: service,
          settingsLoader: () async => contract,
          settingsSaver: (s) async => contract = s,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  bool switchValue(WidgetTester t) =>
      t.widget<Switch>(find.byKey(const ValueKey('memory-switch'))).value;

  testWidgets('is on by default and shows the explanation', (t) async {
    await open(t);
    expect(switchValue(t), isTrue);
    expect(find.text('记忆'), findsWidgets);
    expect(find.byKey(const ValueKey('memory-desc')), findsOneWidget);
    expect(find.byKey(const ValueKey('memory-off')), findsNothing);
  });

  testWidgets('shows the empty state when nothing is remembered', (t) async {
    await open(t);
    expect(find.byKey(const ValueKey('memory-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('memory-clear')), findsNothing);
  });

  testWidgets('lists what the coach remembers', (t) async {
    await service.addPreference('组中少说点');
    await service.addBodyStatus('最近膝盖不舒服');
    await open(t);
    expect(find.text('组中少说点'), findsOneWidget);
    expect(find.text('最近膝盖不舒服'), findsOneWidget);
    expect(find.text('偏好'), findsOneWidget);
    expect(find.text('身体'), findsOneWidget);
    expect(find.byKey(const ValueKey('memory-empty')), findsNothing);
  });

  testWidgets('turning it off is saved and explained', (t) async {
    await open(t);
    await t.tap(find.byKey(const ValueKey('memory-switch')));
    await t.pumpAndSettle();
    expect(switchValue(t), isFalse);
    expect(await service.isEnabled(), isFalse);
    expect(find.byKey(const ValueKey('memory-off')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('memory-empty')),
      findsNothing,
      reason: '关闭时不显示“还没有记忆”的空状态',
    );
  });

  testWidgets('turning it back on works', (t) async {
    await service.setEnabled(false);
    await open(t);
    expect(switchValue(t), isFalse);
    await t.tap(find.byKey(const ValueKey('memory-switch')));
    await t.pumpAndSettle();
    expect(await service.isEnabled(), isTrue);
    expect(find.byKey(const ValueKey('memory-off')), findsNothing);
  });

  testWidgets(
    'while off the existing entries are still visible and deletable',
    (t) async {
      await service.addPreference('组中少说点');
      await service.setEnabled(false);
      await open(t);
      expect(find.text('组中少说点'), findsOneWidget);
      await t.tap(find.byTooltip('删除'));
      await t.pumpAndSettle();
      expect(find.text('组中少说点'), findsNothing);
    },
  );

  testWidgets('deleting one entry keeps the others', (t) async {
    await service.addPreference('组中少说点');
    await service.addPreference('多鼓励我');
    await open(t);
    await t.tap(find.byTooltip('删除').first);
    await t.pumpAndSettle();
    expect((await service.entries()), hasLength(1));
    expect(find.byTooltip('删除'), findsOneWidget);
  });

  testWidgets('clearing everything asks first and can be cancelled', (t) async {
    await service.addPreference('组中少说点');
    await open(t);
    await t.tap(find.byKey(const ValueKey('memory-clear')));
    await t.pumpAndSettle();
    expect(find.text('清除全部记忆'), findsWidgets);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(await service.entries(), hasLength(1));
  });

  testWidgets('confirming clears the content and keeps the switch', (t) async {
    await service.addPreference('组中少说点');
    await open(t);
    await t.tap(find.byKey(const ValueKey('memory-clear')));
    await t.pumpAndSettle();
    await t.tap(find.text('清除'));
    await t.pumpAndSettle();
    expect(await service.entries(), isEmpty);
    expect(await service.isEnabled(), isTrue);
    expect(find.byKey(const ValueKey('memory-empty')), findsOneWidget);
  });

  testWidgets('a background sync that brings new content refreshes the page', (
    t,
  ) async {
    await open(t);
    expect(find.byKey(const ValueKey('memory-empty')), findsOneWidget);
    await service.addPreference('从另一台手机同步来的');
    MemoryProvider.syncTick.value++;
    await t.pumpAndSettle();
    expect(find.text('从另一台手机同步来的'), findsOneWidget);
    expect(find.byKey(const ValueKey('memory-empty')), findsNothing);
  });

  testWidgets('a failed background refresh keeps what is already shown', (
    t,
  ) async {
    await service.addPreference('组中少说点');
    final flaky = _FlakyStore(LocalMemoryStore(kv));
    final svc = MemoryService(store: flaky, userId: 'u1');
    t.view.physicalSize = const Size(900, 2400);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: MemoryPage(
          service: svc,
          settingsLoader: () async => contract,
          settingsSaver: (s) async => contract = s,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('组中少说点'), findsOneWidget);
    flaky.fail = true;
    svc.invalidate();
    MemoryProvider.syncTick.value++;
    await t.pumpAndSettle();
    expect(find.text('组中少说点'), findsOneWidget);
    expect(find.text('我这会儿没读到记忆，过一会儿再试'), findsNothing);
  });

  testWidgets('a storage failure shows a retry instead of a blank page', (
    t,
  ) async {
    final broken = MemoryService(store: _BrokenStore(), userId: 'u1');
    t.view.physicalSize = const Size(900, 2400);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: MemoryPage(
          service: broken,
          settingsLoader: () async => contract,
          settingsSaver: (s) async => contract = s,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('我这会儿没读到记忆，过一会儿再试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('the settings page has an entry that opens it', (t) async {
    t.view.physicalSize = const Size(900, 2400);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      AppSessionScope(
        session: AppSession()..id = 'u-settings',
        child: const MaterialApp(home: SettingPage()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('记忆'), findsOneWidget);
    expect(find.text('管理 Lumi 记住的偏好和身体状况'), findsOneWidget);
    await t.tap(find.text('记忆'));
    await t.pumpAndSettle();
    // 进入了记忆页：有开关和说明。
    expect(find.byKey(const ValueKey('memory-switch')), findsOneWidget);
    expect(find.byKey(const ValueKey('memory-desc')), findsOneWidget);
  });
}

class _BrokenStore implements MemoryStore {
  @override
  Future<UserMemory> load(String userId) async => throw StateError('disk');
  @override
  Future<void> save(String userId, UserMemory memory) async =>
      throw StateError('disk');
  @override
  Future<void> clear(String userId) async => throw StateError('disk');
}

class _FlakyStore implements MemoryStore {
  _FlakyStore(this.inner);
  final MemoryStore inner;
  bool fail = false;

  @override
  Future<UserMemory> load(String userId) async {
    if (fail) throw StateError('network');
    return inner.load(userId);
  }

  @override
  Future<void> save(String userId, UserMemory memory) =>
      inner.save(userId, memory);
  @override
  Future<void> clear(String userId) => inner.clear(userId);
}
