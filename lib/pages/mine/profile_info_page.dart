import 'package:flutter/material.dart';

import '../../models/user_profile.dart';
import '../../widgets/error_view.dart';
import '../../widgets/info_tile.dart';

class ProfileInfoPage extends StatefulWidget {
  const ProfileInfoPage({super.key});

  @override
  State<ProfileInfoPage> createState() => _ProfileInfoPageState();
}

class _ProfileInfoPageState extends State<ProfileInfoPage> {
  late final Future<UserProfile> _profile = UserProfile.load();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('个人信息')),
      body: FutureBuilder<UserProfile>(
        future: _profile,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return ErrorView(message: snapshot.error.toString());
          }
          final profile = snapshot.data!;
          return ListView(
            children: [
              InfoTile(Icons.person, '昵称', profile.nickName),
              InfoTile(Icons.phone, '手机号码', profile.phone),
              InfoTile(Icons.email, '邮箱', profile.email),
              // InfoTile(Icons.verified_user, '岗位', profile.postGroup),
              // InfoTile(Icons.groups, '角色', profile.roleGroup),
              InfoTile(Icons.calendar_month, '创建日期', profile.createTime),
            ],
          );
        },
      ),
    );
  }
}
