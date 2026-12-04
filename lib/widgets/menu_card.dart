import 'package:flutter/material.dart';

import '../app/lumi_design.dart';
import '../models/menu_entry.dart';

class MenuCard extends StatelessWidget {
  const MenuCard({super.key, required this.items});

  final List<MenuEntry> items;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: Lumi.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final item in items)
            ListTile(
              minLeadingWidth: 36,
              leading: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: Lumi.skyTint,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(item.icon, color: Lumi.skyTintInk, size: 20),
              ),
              title: Text(item.title),
              trailing: item.value == null
                  ? const Icon(Icons.chevron_right, color: Lumi.inkMuted)
                  : Text(
                      item.value!,
                      style: const TextStyle(color: Lumi.inkSecondary),
                    ),
              onTap: item.onTap,
            ),
        ],
      ),
    );
  }
}
