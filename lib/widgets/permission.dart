import 'package:flutter/widgets.dart';

import '../app/auth.dart';

class HasRole extends StatelessWidget {
  const HasRole({
    super.key,
    required this.roles,
    required this.child,
    this.fallback = const SizedBox.shrink(),
  }) : assert(roles.length > 0, 'roles must not be empty');

  final List<String> roles;
  final Widget child;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    return Auth.of(context).hasRoleOr(roles) ? child : fallback;
  }
}

class HasPermi extends StatelessWidget {
  const HasPermi({
    super.key,
    required this.permissions,
    required this.child,
    this.fallback = const SizedBox.shrink(),
  }) : assert(permissions.length > 0, 'permissions must not be empty');

  final List<String> permissions;
  final Widget child;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    return Auth.of(context).hasPermiOr(permissions) ? child : fallback;
  }
}
