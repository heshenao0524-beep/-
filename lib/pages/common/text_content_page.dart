import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';

class TextContentPage extends StatelessWidget {
  const TextContentPage({
    super.key,
    required this.title,
    required this.content,
  });

  final String title;
  final String content;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Lumi.canvas,
      appBar: AppBar(title: Text(title)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(Lumi.gutter),
        child: LumiCard(
          padding: const EdgeInsets.all(18),
          child: Text(
            content,
            style: const TextStyle(fontSize: 15, height: 1.7, color: Lumi.ink),
          ),
        ),
      ),
    );
  }
}
