import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/app_version_api.dart';
import 'package:flutter_lina/models/app_version.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/mine/app_version_page.dart';

void main() {
  testWidgets('Android 拉取平台版本列表，有更高版本时展示立即更新', (tester) async {
    _useDesignSize(tester);
    final api = _FakeAppVersionApi([
      AppVersion(
        versionCode: 102,
        versionName: '1.0.2',
        updateContent: '修复若干已知问题\n优化启动速度',
        downloadUrl: 'https://example.com/lina-1.0.2.apk',
        publishedAt: DateTime(2026, 11, 10),
      ),
      AppVersion(
        versionCode: 101,
        versionName: '1.0.1',
        updateContent: '首个正式版本',
        publishedAt: DateTime(2026, 11, 9),
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: AppVersionPage(
          api: api,
          currentVersion: '1.0.1',
          platform: 'android',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.platform, 'android');
    expect(find.text('版本更新'), findsOneWidget);
    expect(find.text('v1.0.1 · Android'), findsOneWidget);
    expect(find.text('v1.0.2'), findsOneWidget);
    expect(find.text('v1.0.1'), findsOneWidget);
    expect(find.text('修复若干已知问题'), findsOneWidget);
    // 低版本标为「当前」，最新版本标为「最新」
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('立即更新'), findsOneWidget);
    expect(find.text('已是最新版本'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有更高版本时底部提示已是最新，不出现更新按钮', (tester) async {
    _useDesignSize(tester);
    final api = _FakeAppVersionApi([
      AppVersion(
        versionCode: 101,
        versionName: '1.0.1',
        updateContent: '首个正式版本',
        publishedAt: DateTime(2026, 11, 9),
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: AppVersionPage(
          api: api,
          currentVersion: '1.0.1',
          platform: 'android',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('立即更新'), findsNothing);
    expect(find.text('已是最新版本'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iOS 平台查询 ios 版本并展示平台标签', (tester) async {
    _useDesignSize(tester);
    final api = _FakeAppVersionApi([
      AppVersion(
        versionCode: 102,
        versionName: '1.0.2',
        updateContent: '适配 iOS 26',
        downloadUrl: 'https://apps.apple.com/app/id000000',
        publishedAt: DateTime(2026, 11, 10),
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: AppVersionPage(
          api: api,
          currentVersion: '1.0.1',
          platform: 'ios',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.platform, 'ios');
    expect(find.text('v1.0.1 · iOS'), findsOneWidget);
    expect(find.text('立即更新'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('接口失败时展示重试入口', (tester) async {
    _useDesignSize(tester);
    final api = _FakeAppVersionApi(const [])..error = '网络连接超时';

    await tester.pumpWidget(
      MaterialApp(
        home: AppVersionPage(
          api: api,
          currentVersion: '1.0.1',
          platform: 'android',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('版本信息加载失败'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);
    expect(find.text('立即更新'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _FakeAppVersionApi extends AppVersionApi {
  _FakeAppVersionApi(this.versions)
    : super(LiNaApiClient(baseUrl: 'http://localhost'));

  final List<AppVersion> versions;
  Object? error;
  String? platform;

  @override
  Future<List<AppVersion>> listPublished(String platform) async {
    this.platform = platform;
    final error = this.error;
    if (error != null) {
      throw error;
    }
    return versions;
  }
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
