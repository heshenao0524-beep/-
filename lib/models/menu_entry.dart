import 'package:flutter/material.dart';

class MenuEntry {
  const MenuEntry(this.icon, this.title, this.onTap) : value = null;

  const MenuEntry.staticText(this.icon, this.title, this.value) : onTap = null;

  final IconData icon;
  final String title;
  final String? value;
  final VoidCallback? onTap;
}
