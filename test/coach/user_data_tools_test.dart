import 'dart:io';
import 'package:flutter_lina/coach/training_journal.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_lina/coach/coach_tools.dart';
import 'package:flutter_lina/call/call_tools.dart';
import 'package:flutter_lina/coach/user_data_tools.dart';
import 'package:flutter_lina/coach/user_data_source.dart';
import 'package:flutter_lina/coach/local_report_store.dart';
import 'package:flutter_lina/memory/memory_provider.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/v1/lina_settings.dart';
import 'package:flutter_lina/models/dict_item.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/memory/prefs_key_value_store.dart';
import 'package:flutter_lina/models/v1/training_report.dart';
import 'package:flutter_lina/video/training_video_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/coach_data_fixture.dart';

class _Videos extends TrainingVideoStore {
  @override
  Future<List<TrainingClip>> loadClips() async => [
    for (final who in ['u1', 'u1', 'stranger', null])
      TrainingClip(
        id: 'id',
        sessionId: 'session',
        planTitle: 'plan-$who',
        ownerId: who,
        exerciseCode: 'fly',
        exerciseName: '夹胸',
        setIndex: 1,
        videoPath: '/private/x.mp4',
        trackPath: '/private/x.json',
        createdAt: DateTime(2026),
        remoteUrl: 'https://private-video',
      ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CoachDataFixture f;
  late CoachDataTools t;
  String toolFor(String topic) {
    if (schedulePlanTopics.contains(topic)) return 'query_schedule_plan';
    if (trainingRecordTopics.contains(topic)) return 'query_training_records';
    if (userProfileTopics.contains(topic)) return 'query_user_profile';
    if (memoriesAndSettingsTopics.contains(topic)) {
      return 'query_memories_and_settings';
    }
    return 'query_user_profile';
  }

  Future<DataResult> read(String topic, [DataResult more = const {}]) =>
      t.handle(toolFor(topic), {'topic': topic, ...more});
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    f = CoachDataFixture();
    t = f.session();
  });
  test(
    'training and both phone modes advertise the same shared tools exactly once',
    () {
      for (final group in [trainingTools, callTools]) {
        for (final d in coachDataTools) {
          expect(group.where((x) => x.name == d.name).single, same(d));
        }
      }
    },
  );
  test('only requested domain is fetched; date-sorted across pages', () async {
    for (var i = 1; i <= 11; i++) {
      final d = '2026-11-${i.toString().padLeft(2, '0')}';
      f.rows[d] = {'recordDate': d, 'weightKg': 60 + i};
    }
    final first = await read('body_metrics');
    final second = await read('body_metrics', {'page': 2});
    expect(first['total'], 11);
    expect(first['next_page'], 2);
    expect((first['items'] as List).first['date'], '2026-11-11');
    expect(second['items'], hasLength(3));
    expect(second.containsKey('next_page'), false);
    expect(f.gets.toSet(), {'/app/business/bodyMetrics/mine'});
  });
  test(
    'write matches body data page, preserves same-day body fat, never imports prior fat',
    () async {
      Future<DataResult> save(DataResult args) =>
          t.handle('record_body_metrics', args);
      await save({'weight_kg': 68, 'date': '2026-12-01', 'body_fat_pct': 21});
      await save({'weight_kg': 67, 'date': '2026-12-01'});
      expect(f.rows['2026-12-01']!['bodyFatPct'], 21);
      final r = await save({'weight_kg': 66});
      expect(r['status'], 'saved');
      expect(f.rows['2026-12-02']!['bodyFatPct'], isNull);
      expect(
        ((await read('body_metrics'))['items'] as List).first['weight_kg'],
        66,
      );
      for (final args in [
        <String, Object?>{'weight_kg': 67, 'userId': 'b'},
        {'weight_kg': 0},
        {'weight_kg': double.nan},
        {'weight_kg': 301},
        {'weight_kg': 66, 'date': '2026-02-30'},
        {'weight_kg': 66, 'date': '2026-12-03'},
        {'weight_kg': 66, 'body_fat_pct': 101},
      ]) {
        expect((await save(args))['status'], 'invalid');
      }
      expect(f.writes, 3);
      f.failWrite = true;
      expect((await save({'weight_kg': 80}))['status'], 'unavailable');
    },
  );
  test(
    'invalid envelope, unsuccessful read, empty source, and login are distinct',
    () async {
      expect((await read('body_metrics'))['status'], 'empty');
      f.others['/app/business/bodyMetrics/mine'] = {'unexpected': true};
      expect((await read('body_metrics'))['status'], 'unavailable');
      expect((await read('profile'))['status'], 'unavailable');
      expect((await read('bogus'))['status'], 'invalid');
      // Cross-domain topic or cross-domain parameters are rejected immediately.
      expect(
        (await t.handle('query_schedule_plan', {'topic': 'body_metrics'}))['status'],
        'invalid',
      );
      expect(
        (await t.handle('query_training_records', {
          'topic': 'reports',
          'from': '2026-12-01',
        }))['status'],
        'invalid',
      );
      expect(
        (await t.handle('query_schedule_plan', {
          'topic': 'schedule',
          'exercise': '夹胸',
        }))['status'],
        'invalid',
      );
      expect(
        (await t.handle('query_user_data', {'topic': 'profile'}))['status'],
        'invalid',
      );
      expect(
        (await read('profile', {'user_id': 'other'}))['status'],
        'invalid',
      );
      f.owner = '';
      expect((await read('profile'))['status'], 'unauthenticated');
    },
  );
  test(
    'switch in flight: no stale personal result and no POST under second login',
    () async {
      final gate = Completer<void>();
      f.waitForRead = gate.future;
      final query = read('body_metrics');
      final write = t.handle('record_body_metrics', {'weight_kg': 88});
      f.owner = 'u2';
      gate.complete();
      expect((await query)['status'], 'unauthenticated');
      expect((await write)['status'], 'unauthenticated');
      expect(f.writes, 0);
    },
  );
  test(
    'profile exposes only coach-relevant fields; today falls back to scheduled action targets',
    () async {
      f.others['/system/user/profile'] = {
        'data': {
          'nickName': '阿甲',
          'heightCm': 171,
          'token': 'private',
          'phonenumber': 'private',
          'roles': ['private'],
        },
      };
      expect((await read('profile'))['items'], [
        {'nickName': '阿甲', 'heightCm': 171},
      ]);
      f.others['/app/business/schedule/mine'] = {
        'data': [
          {
            'scheduledDate': '2026-12-02 16:00',
            'planTemplateId': 3,
            'planName': '胸部',
          },
        ],
      };
      f.others['/app/business/planTemplate/mine/3'] = {
        'data': {
          'name': '胸部',
          'items': [
            {'exerciseName': '夹胸', 'targetSets': 3, 'targetReps': 12},
          ],
        },
      };
      final r = await read('today_actions');
      expect(r['source'], 'schedule_templates');
      expect(jsonEncode(r), contains('夹胸'));
      expect(jsonEncode(r), contains('"sets":3'));
      f.others.remove('/app/business/planTemplate/mine/3');
      expect((await read('planned_actions'))['status'], 'partial');
    },
  );
  test(
    'questionnaire uses UI labels and never confuses targets with measurements or unknown injury codes',
    () async {
      f.others['/app/question/list'] = {
        'data': [
          {
            'goalCode': 'strength',
            'injuryCodes': 'unresolved',
            'targetWeightKg': 64,
          },
        ],
      };
      t = CoachDataTools(
        currentOwner: () => f.owner,
        source: CoachDataSource(
          api: f,
          dictLoader: (type, {bool refresh = false}) async =>
              type == 'training_goal'
              ? [const DictItem(label: '增肌', value: 'strength')]
              : [],
        ),
      );
      final result = await read('questionnaires');
      final row = (result['items'] as List).single;
      expect(result['status'], 'partial');
      expect(row['goal'], '增肌');
      expect(row['target_kg'], 64);
      expect(row, isNot(contains('weight_kg')));
      expect(jsonEncode(result), isNot(contains('unresolved')));
    },
  );
  test(
    'settings, phone notices, feedback status, preferences and cloud archive metadata use their own sources',
    () async {
      addTearDown(MemoryProvider.clearTestOverrides);
      MemoryProvider.applySettings(
        const LinaSettings(memoryEnabled: false, reminderAdvanceMinutes: 15),
      );
      final settings = (await read('settings'))['items'] as List;
      expect(settings.single['reminder_advance_minutes'], 15);
      await ChatInbox(
        store: PrefsKeyValueStore(),
        userId: f.owner,
      ).recordMissedCall(callId: 'c', scheduledAt: DateTime(2026));
      expect(jsonEncode(await read('call_notices')), contains('missed_call'));
      f.others['/app/business/preferences/mine'] = {
        'data': {'trainingExperience': '入门', 'trainEquipment': '["哑铃"]'},
      };
      expect(jsonEncode(await read('preferences')), contains('哑铃'));
      f.others['/app/monitor/feedback/mine'] = {
        'total': 1,
        'rows': [
          {'status': 'replied', 'contact': 'private'},
        ],
      };
      final feedback = jsonEncode(await read('feedback'));
      expect(feedback, contains('replied'));
      expect(feedback, isNot(contains('private')));
      f.others['/api/v1/video/list'] = {
        'data': [
          {'videoUrl': 'private', 'uploadTime': '2026-11-30'},
        ],
      };
      final videos = jsonEncode(await read('cloud_videos'));
      expect(videos, contains('2026-11-30'));
      expect(videos, isNot(contains('private')));
    },
  );

  test(
    'reports merge with device, detail only for owned report, never returns video urls',
    () async {
      final temp = await Directory.systemTemp.createTemp('lumi-query-test-');
      addTearDown(() => temp.delete(recursive: true));
      t = CoachDataTools(
        currentOwner: () => f.owner,
        source: CoachDataSource(
          api: f,
          journal: TrainingJournal(root: () async => temp),
        ),
      );
      await LocalReportStore(null, () => f.owner).add(
        const TrainingReport(
          id: 'r1',
          date: '2026-12-01',
          totalReps: 8,
          videoUrl: 'private',
        ),
      );
      expect((await read('reports'))['status'], 'partial');
      f.others['/api/v1/reports'] = {
        'rows': [
          {'id': 'r1', 'totalReps': 8},
        ],
      };
      expect((await read('reports'))['total'], 1);
      f.others['/api/v1/reports/r1'] = {
        'data': {
          'id': 'r1',
          'actions': [
            {'name': '夹胸', 'reps': 8},
          ],
          'videoUrl': 'private',
        },
      };
      final r = jsonEncode(await read('reports', {'report_id': 'r1'}));
      expect(r, contains('夹胸'));
      expect(r, isNot(contains('private')));
      expect(
        (await read('reports', {'report_id': 'other'}))['status'],
        'empty',
      );
      expect(f.gets, isNot(contains('/api/v1/reports/other')));
    },
  );
  test(
    'only grouped owned video metadata; no anonymous, other account or file paths',
    () async {
      t = CoachDataTools(
        currentOwner: () => f.owner,
        source: CoachDataSource(api: f, videos: _Videos()),
      );
      final r = await read('video_plans');
      expect(r['total'], 1);
      expect((r['items'] as List).single['clips'], 2);
      for (final token in ['stranger', 'null', 'private', 'x.mp4', 'x.json']) {
        expect(jsonEncode(r), isNot(contains(token)));
      }
    },
  );
  test(
    'corrections distinguish disputes, filter by exercise, and obey both memory switches',
    () async {
      addTearDown(MemoryProvider.clearTestOverrides);
      MemoryProvider.applySettings(const LinaSettings(memoryEnabled: true));
      MemoryProvider.useStoreForTesting(
        LocalMemoryStore(MemoryKeyValueStore()),
      );
      final m = MemoryProvider.forUser(f.owner);
      await m.recordSet(
        SetHistory(
          date: DateTime(2026),
          exerciseCode: 'fly',
          exerciseName: '夹胸',
          setIndex: 1,
          reps: 8,
          targetReps: 10,
          errors: {'耸肩': 2},
          disputed: ['耸肩'],
        ),
      );
      final r = await read('set_history', {'exercise': '夹胸'});
      final row = (r['items'] as List).single;
      expect(row['all'], {'耸肩': 2});
      expect(row['disputed'], ['耸肩']);
      expect(
        (await read('set_history', {'exercise': '深蹲'}))['status'],
        'empty',
      );
      await m.setEnabled(false);
      expect((await read('set_history'))['status'], 'disabled');
      MemoryProvider.applySettings(const LinaSettings(memoryEnabled: false));
      expect((await read('summaries'))['status'], 'disabled');
    },
  );
}
