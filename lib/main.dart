import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

import 'app/cache.dart';
import 'app/lina_app.dart';

export 'app/lina_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load();
  await Cache.initialize();
  runApp(const LiNaMobileApp());
}
