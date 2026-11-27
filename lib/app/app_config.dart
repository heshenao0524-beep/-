import 'package:flutter_dotenv/flutter_dotenv.dart';

class AppConfig {
  const AppConfig._();

  static const name = '聆悦健身';
  static const website = 'https://www.lingxin.asia/lingyue/';
  static String get version => dotenv.get('APP_VERSION');

  /// APP_VERSION 去掉点号后的整数版本号，例如 `1.0.1` → `101`。
  /// 用于动作库接口按版本过滤（`version` 查询参数）。
  static int? get versionNumber {
    try {
      final base = (dotenv.maybeGet('APP_VERSION') ?? '').split('+').first;
      final digits = base.replaceAll(RegExp(r'[^0-9]'), '');
      return int.tryParse(digits);
    } catch (_) {
      // 单元测试 / 尚未加载 .env 时不带版本参数。
      return null;
    }
  }

  //   上线待修改
  static const agreements = [
    Agreement('隐私政策', 'https://www.lingxin.asia/legal/privacy-policy.html'),
    Agreement('用户服务协议', 'https://www.lingxin.asia/legal/user-agreement.html'),
  ];
}

class Agreement {
  const Agreement(this.title, this.url);

  final String title;
  final String url;
}

class AppBanner {
  const AppBanner(this.title, this.subtitle);

  final String title;
  final String subtitle;
}
