import 'package:flutter/material.dart';

import '../app/lumi_design.dart';

class LoginHeader extends StatelessWidget {
  const LoginHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const LumiAvatar(size: 78),
        const SizedBox(height: 18),
        Text(
          title,
          style: const TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w600,
            color: Lumi.ink,
          ),
        ),
        const SizedBox(height: 8),
        const Text('陪你稳稳练好每一次', style: TextStyle(color: Lumi.inkSecondary)),
      ],
    );
  }
}
