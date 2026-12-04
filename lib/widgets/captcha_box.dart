import 'package:flutter/material.dart';

import '../app/lumi_design.dart';

import '../models/captcha_state.dart';

class CaptchaBox extends StatelessWidget {
  const CaptchaBox({super.key, required this.state, required this.onRefresh});

  final CaptchaState state;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(Lumi.radiusMd),
      onTap: state.isLoading ? null : onRefresh,
      child: Container(
        width: 100,
        height: 52,
        alignment: Alignment.center,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Lumi.surface,
          borderRadius: BorderRadius.circular(Lumi.radiusMd),
          border: Border.all(color: Lumi.border),
        ),
        child: _content(),
      ),
    );
  }

  Widget _content() {
    if (state.isLoading) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (state.error != null || state.imageBytes == null) {
      return const Text(
        '点击重试',
        style: TextStyle(color: Lumi.danger, fontSize: 12),
      );
    }

    return Image.memory(
      state.imageBytes!,
      width: 100,
      height: 52,
      fit: BoxFit.cover,
      gaplessPlayback: true,
    );
  }
}
