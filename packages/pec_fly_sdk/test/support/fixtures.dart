// Test-only config loader. The SDK does not read the filesystem at runtime; tests load the committed
// pec-fly config (the same assets the mobile app bundles) from disk purely to construct a session.
import 'dart:convert';
import 'dart:io';

/// Resolve the fitness asset directory. Tests run with CWD = package root (packages/pec_fly_sdk);
/// the config lives in the sibling example app's assets. Also honor PEC_FLY_ASSETS if set.
/// Resolve the fitness asset directory. Tests run with CWD = package root
/// (packages/pec_fly_sdk). In this integrated project the config lives at the
/// app root's assets/fitness (../../assets/fitness); the old standalone-SDK
/// layout kept it under a sibling example app. Both are tried, plus
/// PEC_FLY_ASSETS as an explicit override.
String assetsDir() {
  final override = Platform.environment['PEC_FLY_ASSETS'];
  if (override != null && Directory(override).existsSync()) return override;
  for (final candidate in [
    // Integrated into flutter_lina: assets live at the app root.
    '../../assets/fitness',
    '../assets/fitness',
    // Legacy standalone-SDK layout (sibling example app).
    '../../example/assets/fitness',
    '../example/assets/fitness',
    'example/assets/fitness',
  ]) {
    if (Directory(candidate).existsSync()) return candidate;
  }
  throw StateError(
    'Cannot locate assets/fitness; set PEC_FLY_ASSETS to the fitness asset dir.',
  );
}

/// Read one fitness asset JSON (relative to [assetsDir]), BOM-stripped. Shared
/// by every test that needs committed config, so the path-resolution logic
/// lives in exactly one place.
Map<String, dynamic> readAsset(String relative) {
  final text = File('${assetsDir()}/$relative').readAsStringSync();
  return jsonDecode(text.replaceFirst('﻿', '')) as Map<String, dynamic>;
}

/// The committed pec-fly configuration triple (action/profile/rules), as the app would load it.
Map<String, dynamic> loadConfig() => {
  'action': readAsset('actions/pec_fly_handle.json'),
  'profile': readAsset('profiles/pec_fly/front_session_scale.json'),
  'rules': readAsset('rules/pec_fly_handle.rules.json'),
};
