import 'package:flutter/material.dart';

import '../../app/app_config.dart';
import '../../models/menu_entry.dart';
import '../../widgets/menu_card.dart';
import '../common/web_link_page.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('关于我们')),
      body: ListView(
        children: [
          const SizedBox(height: 30),
          Center(
            child: Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF246BFE), Color(0xFF18B6FF)],
                ),
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Icon(
                Icons.eco_rounded,
                color: Colors.white,
                size: 48,
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Center(
            child: Text(
              '聆悦健身',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 18),
          MenuCard(
            items: [
              MenuEntry.staticText(Icons.info, '版本信息', 'v${AppConfig.version}'),
              MenuEntry.staticText(Icons.email, '官方邮箱', 'support@lingxin.asia'),
              MenuEntry(
                Icons.public,
                '官方网站',
                () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const WebLinkPage(
                      title: '聆悦健身官网',
                      url: AppConfig.website,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 50),
          const Center(
            child: Text(
              'Copyright © 2026 聆悦健身 All Rights Reserved.',
              style: TextStyle(color: Color(0xFF999999)),
            ),
          ),
        ],
      ),
    );
  }
}
