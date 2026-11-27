import 'package:flutter/material.dart';

import '../models/menu_entry.dart';

class MenuCard extends StatelessWidget {
  const MenuCard({super.key, required this.items});

  final List<MenuEntry> items;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        children: [
          for (final item in items)
            ListTile(
              minLeadingWidth: 36,
              leading: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF2FF),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  item.icon,
                  color: const Color(0xFF246BFE),
                  size: 20,
                ),
              ),
              title: Text(item.title),
              trailing: item.value == null
                  ? const Icon(Icons.chevron_right)
                  : Text(
                      item.value!,
                      style: const TextStyle(color: Color(0xFF606266)),
                    ),
              onTap: item.onTap,
            ),
        ],
      ),
    );
  }
}
