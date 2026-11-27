import 'package:flutter/material.dart';

class InfoTile extends StatelessWidget {
  const InfoTile(this.icon, this.title, this.value, {super.key});

  final IconData icon;
  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: Text(value),
    );
  }
}
