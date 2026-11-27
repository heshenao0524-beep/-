import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:flutter_lina/fitness/fitness_action.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late Map<String, dynamic> rules;
  late num originalThreshold;

  Future<void> write(Object? value) async {
    final folder = Directory('${directory.path}/fitness_overrides');
    await folder.create();
    await File(
      '${folder.path}/pec_fly_handle.rules.json',
    ).writeAsString(value is String ? value : jsonEncode(value));
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fitness-overrides-');
    messenger.setMockMethodCallHandler(storage, (_) async => directory.path);
    rules =
        jsonDecode(
              await File(
                'assets/fitness/rules/pec_fly_handle.rules.json',
              ).readAsString(),
            )
            as Map<String, dynamic>;
    originalThreshold = rules['rules']['open_range']['threshold'] as num;
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(storage, null);
    await directory.delete(recursive: true);
  });

  test('loading one action does not read an unrelated broken action', () async {
    const channel = BasicMessageChannel<ByteData?>(
      'flutter/assets',
      BinaryCodec(),
    );
    const selected = 'assets/fitness/actions/incline_chest_press.json';
    const broken = 'assets/fitness/actions/pec_fly_handle.json';
    final descriptions = <String>[];
    rootBundle.clear();
    messenger.setMockDecodedMessageHandler(channel, (message) async {
      final path = Uri.decodeFull(
        utf8.decode(
          message!.buffer.asUint8List(
            message.offsetInBytes,
            message.lengthInBytes,
          ),
        ),
      );
      if (path.startsWith('assets/fitness/actions/') &&
          !path.endsWith('/index.json')) {
        descriptions.add(path);
      }
      final bytes = path == broken
          ? utf8.encode('{ invalid JSON')
          : await File(path).readAsBytes();
      return ByteData.sublistView(bytes);
    });
    addTearDown(() {
      messenger.setMockDecodedMessageHandler(channel, null);
      rootBundle.clear();
    });
    final action = await FitnessAction.load(
      'incline_chest_press',
      assetOnly: true,
    );
    expect(action.id, 'incline_chest_press');
    expect(descriptions, [selected]);
  });

  test(
    'missing override uses assets without creating the override directory',
    () async {
      final action = await FitnessAction.load('pec_fly_handle');
      expect(
        action.rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
      expect(
        Directory('${directory.path}/fitness_overrides').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'valid override loads, assetOnly bypasses it, and existing sessions stay frozen',
    () async {
      rules['rules']['open_range']['threshold'] = 160.0;
      await write(rules);
      final first = await FitnessAction.load('pec_fly_handle');
      expect(first.rules['rules']['open_range']['threshold'], 160);
      final session = PecFlySession.createSession(
        first.toMessage(),
        view: 'front',
      );
      rules['rules']['open_range']['threshold'] = 165.0;
      await write(rules);
      final next = await FitnessAction.load('pec_fly_handle');
      final newer = PecFlySession.createSession(
        next.toMessage(),
        view: 'front',
      );
      expect(
        newer.debugOpeningAngleAt(
          .2,
          'complete_reversal_confirmed',
          1,
        )['threshold'],
        165,
      );
      session.reset();
      expect(
        session.debugOpeningAngleAt(
          .2,
          'complete_reversal_confirmed',
          1,
        )['threshold'],
        160,
      );
      final bundled = await FitnessAction.load(
        'pec_fly_handle',
        assetOnly: true,
      );
      expect(
        bundled.rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
    },
  );

  test(
    'malformed, non-object and SDK-invalid overrides fall back to complete assets',
    () async {
      for (final value in [
        '{broken',
        <Object>[],
        {'exercise': 'wrong', 'rules': rules['rules']},
      ]) {
        await write(value);
        final action = await FitnessAction.load('pec_fly_handle');
        expect(action.rules, rules);
      }
      rules['rules']['open_range']['threshold'] = 181;
      await write(rules);
      final action = await FitnessAction.load('pec_fly_handle');
      expect(
        action.rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
    },
  );

  test(
    'unreadable override and unavailable documents path use assets',
    () async {
      await Directory(
        '${directory.path}/fitness_overrides/pec_fly_handle.rules.json',
      ).create(recursive: true);
      expect(
        (await FitnessAction.load(
          'pec_fly_handle',
        )).rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
      messenger.setMockMethodCallHandler(
        storage,
        (_) async => throw const FileSystemException('unavailable'),
      );
      expect(
        (await FitnessAction.load(
          'pec_fly_handle',
        )).rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
    },
  );

  test(
    'override whitelist cannot replace catalog, action or profile',
    () async {
      final folder = Directory('${directory.path}/fitness_overrides');
      await folder.create();
      for (final name in [
        'index.json',
        'pec_fly_handle.json',
        'front_session_scale.json',
      ]) {
        await File('${folder.path}/$name').writeAsString('{"invalid":true}');
      }
      final entries = await FitnessAction.list();
      final action = await FitnessAction.load('pec_fly_handle');
      expect(
        entries.map((e) => e['action_id']),
        containsAll(['pec_fly_handle', 'seated_chest_press']),
      );
      expect(action.profile['exercise'], 'pec_fly_handle');
      expect(
        action.rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
    },
  );

  test(
    'metric rule using a legacy ID falls back without rewriting the override',
    () async {
      final bundled = await FitnessAction.load(
        'seated_chest_press',
        assetOnly: true,
      );
      final edited =
          jsonDecode(jsonEncode(bundled.rules)) as Map<String, dynamic>;
      edited['rules']['bilateral_sync'] = edited['rules']['push_short'];
      final folder = Directory('${directory.path}/fitness_overrides');
      await folder.create();
      final file = File('${folder.path}/seated_chest_press.rules.json');
      final text = jsonEncode(edited);
      await file.writeAsString(text);

      final loaded = await FitnessAction.load('seated_chest_press');
      expect(loaded.rules, bundled.rules);
      expect(await file.readAsString(), text);
    },
  );

  test(
    'enabled retired push_extension override falls back without rewriting the file',
    () async {
      final original = await FitnessAction.load(
        'seated_chest_press',
        assetOnly: true,
      );
      final edited =
          jsonDecode(jsonEncode(original.rules)) as Map<String, dynamic>;
      edited['rules']['push_extension'] = {
        ...?edited['rules']['push_extension'] as Map?,
        'enabled': true,
      };
      edited['rules']['bilateral_sync']['threshold_sec'] = .123;
      final folder = Directory('${directory.path}/fitness_overrides');
      await folder.create();
      final file = File('${folder.path}/seated_chest_press.rules.json');
      final text = jsonEncode(edited);
      await file.writeAsString(text);
      final next = await FitnessAction.load('seated_chest_press');
      expect(next.rules['rules']['bilateral_sync']['threshold_sec'], .3);
      expect(next.rules['rules'].containsKey('push_extension'), false);
      expect(next.rules['rules']['push_short']['feedback_enabled'], false);
      expect(await file.readAsString(), text);
    },
  );

  test(
    'chest press override changes only its own action and invalid input falls back',
    () async {
      final original = await FitnessAction.load('seated_chest_press');
      final edited =
          jsonDecode(jsonEncode(original.rules)) as Map<String, dynamic>;
      // Recreate a complete legacy override; it deliberately replaces the new rules.
      for (final id in ['push_short', 'elbow_rise', 'shrug_ratio']) {
        (edited['rules'] as Map).remove(id);
      }
      for (final id in ['shoulder_shrug', 'elbow_height_open']) {
        edited['rules'][id]['enabled'] = true;
      }
      edited['rules']['bilateral_sync']['threshold_sec'] = .25;
      final folder = Directory('${directory.path}/fitness_overrides');
      await folder.create();
      final file = File('${folder.path}/seated_chest_press.rules.json');
      await file.writeAsString(jsonEncode(edited));
      final next = await FitnessAction.load('seated_chest_press');
      expect(next.rules['rules']['bilateral_sync']['threshold_sec'], .25);
      expect(original.rules['rules'].containsKey('push_extension'), false);
      expect(original.rules['rules']['push_short']['threshold'], .92);
      expect(next.rules['rules'].containsKey('push_short'), false);
      expect(next.rules['rules']['shoulder_shrug']['enabled'], true);
      expect(await file.readAsString(), jsonEncode(edited));
      expect(
        (await FitnessAction.load(
          'seated_chest_press',
          assetOnly: true,
        )).rules['rules']['push_short']['feedback_enabled'],
        false,
      );
      expect(
        (await FitnessAction.load(
          'pec_fly_handle',
        )).rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
      edited['rules']['bilateral_sync']['threshold_sec'] = -.1;
      await file.writeAsString(jsonEncode(edited));
      expect(
        (await FitnessAction.load(
          'seated_chest_press',
        )).rules['rules']['bilateral_sync']['threshold_sec'],
        .3,
      );
    },
  );

  test(
    'in-memory candidate uses a deep copy and the same SDK validator',
    () async {
      final original = await FitnessAction.load('pec_fly_handle');
      final edited =
          jsonDecode(jsonEncode(original.rules)) as Map<String, dynamic>;
      edited['rules']['open_range']['threshold'] = 160;
      final candidate = original.copyWith(rules: edited);
      expect(
        () => PecFlySession.validateConfig(candidate.toMessage()),
        returnsNormally,
      );
      expect(
        original.rules['rules']['open_range']['threshold'],
        originalThreshold,
      );
      edited['rules']['shoulder_shrug']['sides']['left']['recovery_px'] = 9;
      expect(
        () => PecFlySession.validateConfig(candidate.toMessage()),
        throwsArgumentError,
      );
      expect(
        Directory('${directory.path}/fitness_overrides').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'shoulder actions load and accept only the camera views they declare',
    () async {
      const views = {
        'dumbbell_lateral_raise': ['front', 'left_oblique', 'right_oblique'],
        'seated_shoulder_press': ['front', 'left_oblique', 'right_oblique'],
        'rear_delt_fly': ['back'],
      };
      for (final entry in views.entries) {
        final action = await FitnessAction.load(entry.key, assetOnly: true);
        expect(action.action['supported_views'], entry.value);
        for (final view in entry.value) {
          expect(
            () => PecFlySession.createSession(action.toMessage(), view: view),
            returnsNormally,
            reason: '${entry.key} $view',
          );
        }
      }
      final rear = await FitnessAction.load('rear_delt_fly', assetOnly: true);
      expect(
        () => PecFlySession.createSession(rear.toMessage(), view: 'front'),
        throwsA(anything),
      );
    },
  );

  test(
    'shoulder error rules are silent metric rules until calibrated',
    () async {
      const expected = {
        'dumbbell_lateral_raise': ['raise_short', 'raise_over', 'front_raise'],
        'seated_shoulder_press': [
          'press_short',
          'lower_too_deep',
          'elbow_back',
        ],
        'rear_delt_fly': ['bilateral_sync', 'shrug_ratio', 'open_over'],
      };
      for (final entry in expected.entries) {
        final action = await FitnessAction.load(entry.key, assetOnly: true);
        final rules = action.rules['rules'] as Map<String, dynamic>;
        for (final name in entry.value) {
          expect(rules[name]['enabled'], true, reason: '${entry.key} $name');
          expect(
            rules[name]['feedback_enabled'],
            false,
            reason: '${entry.key} $name',
          );
        }
      }
    },
  );

  test(
    'registered projection actions accept cycle overrides and reject unsupported modes',
    () async {
      for (final id in ['flat_chest_press', 'incline_chest_press']) {
        final bundled = await FitnessAction.load(id, assetOnly: true);
        final edited =
            jsonDecode(jsonEncode(bundled.rules)) as Map<String, dynamic>;
        edited['cycle_counting']['minimum_phase_excursion_q'] = .4;
        final folder = Directory('${directory.path}/fitness_overrides');
        await folder.create(recursive: true);
        final file = File('${folder.path}/$id.rules.json');
        await file.writeAsString(jsonEncode(edited));
        expect(
          (await FitnessAction.load(
            id,
          )).rules['cycle_counting']['minimum_phase_excursion_q'],
          .4,
        );
        edited['cycle_counting']['mode'] = 'alternating';
        await file.writeAsString(jsonEncode(edited));
        expect(
          (await FitnessAction.load(id)).rules['cycle_counting']['mode'],
          'bilateral',
        );
        expect((await FitnessAction.load(id)).profile, bundled.profile);
      }
    },
  );
}
