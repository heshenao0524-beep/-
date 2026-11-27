/// 后台字典项（sys_dict_data 的 dictLabel / dictValue / remark）。
class DictItem {
  const DictItem({required this.label, required this.value, this.remark = ''});

  final String label;
  final String value;

  /// 字典备注。后端用它标记特殊选项，例如 remark=exclusive 表示单选（全身）。
  final String remark;

  /// 是否互斥选项：选中后清空同组其他选项。
  bool get isExclusive => remark.trim() == 'exclusive';

  factory DictItem.fromJson(Map<String, dynamic> json) {
    return DictItem(
      label: (json['dictLabel'] ?? '').toString(),
      value: (json['dictValue'] ?? '').toString(),
      remark: (json['remark'] ?? '').toString(),
    );
  }
}
