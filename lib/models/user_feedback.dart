import 'dart:convert';

/// 用户反馈，对应表 `user_feedback` / `AppUserFeedbackController`。
class UserFeedback {
  const UserFeedback({
    this.id,
    this.feedbackType = 'other',
    this.content = '',
    this.contact,
    this.images = const [],
    this.status = 'pending',
    this.reply,
    this.repliedAt,
    this.createdAt,
    this.updatedAt,
    this.replierName,
  });

  final int? id;

  /// problem 问题反馈 / suggestion 功能建议 / other 其他。
  final String feedbackType;
  final String content;

  /// 联系方式（选填）。
  final String? contact;

  /// 截图地址列表。
  final List<String> images;

  /// pending 待处理 / processing 处理中 / resolved 已处理。
  final String status;

  /// 官方回复。
  final String? reply;
  final DateTime? repliedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final String? replierName;

  String get typeLabel => switch (feedbackType) {
    'problem' => '问题反馈',
    'suggestion' => '功能建议',
    _ => '其他',
  };

  String get statusLabel => switch (status) {
    'processing' => '处理中',
    'resolved' => '已处理',
    _ => '待处理',
  };

  bool get hasReply => (reply ?? '').trim().isNotEmpty;

  factory UserFeedback.fromJson(Map<String, Object?> json) {
    return UserFeedback(
      id: _asInt(json['id']),
      feedbackType: _asText(json['feedbackType']) ?? 'other',
      content: _asText(json['content']) ?? '',
      contact: _asText(json['contact']),
      images: _parseImages(json['images']),
      status: _asText(json['status']) ?? 'pending',
      reply: _asText(json['reply']),
      repliedAt: _asDateTime(json['repliedAt']),
      createdAt: _asDateTime(json['createdAt']),
      updatedAt: _asDateTime(json['updatedAt']),
      replierName: _asText(json['replierName']),
    );
  }
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value?.toString() ?? '');
}

String? _asText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

DateTime? _asDateTime(Object? value) {
  final text = _asText(value);
  if (text == null) {
    return null;
  }
  return DateTime.tryParse(text);
}

/// 兼容 JSON 数组和 JSON 字符串两种截图格式。
List<String> _parseImages(Object? value) {
  if (value == null) {
    return const [];
  }
  if (value is List) {
    return [
      for (final item in value)
        if (item.toString().trim().isNotEmpty) item.toString().trim(),
    ];
  }
  final text = value.toString().trim();
  if (text.isEmpty) {
    return const [];
  }
  try {
    final decoded = jsonDecode(text);
    if (decoded is List) {
      return [
        for (final item in decoded)
          if (item.toString().trim().isNotEmpty) item.toString().trim(),
      ];
    }
    return [text];
  } on FormatException {
    // 兼容历史数据里直接存单个相对路径的情况。
    return [text];
  }
}
