import 'package:flutter/material.dart';

class AvatarView extends StatelessWidget {
  const AvatarView({super.key, required this.url, required this.radius});

  final String url;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return CircleAvatar(
      radius: radius,
      backgroundColor: Colors.white,
      backgroundImage: url.isEmpty ? null : NetworkImage(url),
      child: url.isEmpty
          ? Icon(
              Icons.person_rounded,
              size: radius,
              color: const Color(0xFF246BFE),
            )
          : null,
    );
  }
}
