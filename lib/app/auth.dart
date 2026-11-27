import 'package:flutter/widgets.dart';

import 'app_session.dart';

class Auth {
  const Auth._(this._session);

  final AppSession _session;

  static Auth of(BuildContext context) => Auth._(AppSessionScope.of(context));

  bool hasPermi(String permission) {
    return permission.isNotEmpty &&
        (_session.permissions.contains('*:*:*') ||
            _session.permissions.contains(permission));
  }

  bool hasPermiOr(Iterable<String> permissions) {
    return permissions.any(hasPermi);
  }

  bool hasPermiAnd(Iterable<String> permissions) {
    return permissions.isNotEmpty && permissions.every(hasPermi);
  }

  bool hasRole(String role) {
    return role.isNotEmpty &&
        (_session.roles.contains('admin') || _session.roles.contains(role));
  }

  bool hasRoleOr(Iterable<String> roles) {
    return roles.any(hasRole);
  }

  bool hasRoleAnd(Iterable<String> roles) {
    return roles.isNotEmpty && roles.every(hasRole);
  }
}
