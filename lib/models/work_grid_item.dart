import 'package:flutter/material.dart';

class WorkGridItem {
  const WorkGridItem(this.icon, this.title, this.permission, {this.builder});

  final IconData icon;
  final String title;
  final String permission;

  /// 点击后打开的页面；为空时提示“模块建设中”。
  final WidgetBuilder? builder;
}
