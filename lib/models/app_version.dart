/// App 版本，对应后台 `app_versions` 表（`AppVersion` / `AppForVersionController`）。
///
/// 字段口径与后台保持一致：
/// - [platform]：`android` / `ios`；
/// - [versionCode]：整数版本号（如 101），用于比较大小；
/// - [versionName]：展示用版本号（如 1.0.1）；
/// - [forceUpdate]：后台存 0/1，这里转成 bool；
/// - [downloadUrl]：Android 是 APK 地址，iOS 是 App Store 地址；
/// - [status]：`draft` 草稿 / `published` 已发布 / `offline` 已下线。
class AppVersion {
  const AppVersion({
    this.id,
    this.platform = '',
    this.versionCode = 0,
    this.versionName = '',
    this.updateContent = '',
    this.forceUpdate = false,
    this.downloadUrl,
    this.fileSize,
    this.minOsVersion,
    this.status = 'published',
    this.publishedAt,
  });

  final int? id;
  final String platform;
  final int versionCode;
  final String versionName;
  final String updateContent;
  final bool forceUpdate;
  final String? downloadUrl;
  final int? fileSize;
  final String? minOsVersion;
  final String status;
  final DateTime? publishedAt;

  factory AppVersion.fromJson(Map<String, Object?> json) {
    return AppVersion(
      id: _asInt(json['id']),
      platform: _asText(json['platform']) ?? '',
      versionCode: _asInt(json['versionCode']) ?? 0,
      versionName: _asText(json['versionName']) ?? '',
      updateContent: _asText(json['updateContent']) ?? '',
      forceUpdate: _asBool(json['forceUpdate']),
      downloadUrl: _asText(json['downloadUrl']),
      fileSize: _asInt(json['fileSize']),
      minOsVersion: _asText(json['minOsVersion']),
      status: _asText(json['status']) ?? 'published',
      publishedAt: _asDate(json['publishedAt']),
    );
  }

  /// 更新内容按行拆开，去掉空行；列表页逐条展示。
  List<String> get updateLines => [
    for (final line in updateContent.split(RegExp(r'\r?\n')))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  /// 文件大小展示，如 `12.3 MB`；iOS 没有该字段时返回 null。
  String? get fileSizeText {
    final size = fileSize;
    if (size == null || size <= 0) {
      return null;
    }
    if (size >= 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(size / 1024).toStringAsFixed(0)} KB';
  }
}

/// 比较两个版本号，返回 <0 表示 [a] 更旧、0 相等、>0 表示 [a] 更新。
///
/// 按数字段逐段比较，`1.0.10 > 1.0.9`；段数不同时缺失的段按 0 处理，
/// 所以 `1.0` 与 `1.0.0` 相等。
int compareVersion(String a, String b) {
  final left = _versionSegments(a);
  final right = _versionSegments(b);
  final length = left.length > right.length ? left.length : right.length;
  for (var index = 0; index < length; index++) {
    final l = index < left.length ? left[index] : 0;
    final r = index < right.length ? right[index] : 0;
    if (l != r) {
      return l.compareTo(r);
    }
  }
  return 0;
}

List<int> _versionSegments(String version) => [
  for (final part in version.split(RegExp(r'[^0-9]+')))
    if (part.isNotEmpty) int.tryParse(part) ?? 0,
];

String? _asText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is bool) {
    return value ? 1 : 0;
  }
  return int.tryParse(value?.toString() ?? '');
}

bool _asBool(Object? value) {
  if (value is bool) {
    return value;
  }
  return _asInt(value) == 1;
}

DateTime? _asDate(Object? value) {
  final text = _asText(value);
  if (text == null) {
    return null;
  }
  return DateTime.tryParse(text.replaceFirst(' ', 'T'));
}
