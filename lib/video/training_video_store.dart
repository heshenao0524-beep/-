import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../api/v1/video_v1_api.dart';
import '../app/app_session.dart';
import '../memory/memory_provider.dart';

/// 一段已收尾的训练录像（本地登记）。
///
/// 文件组织：`<应用私有目录>/training_videos/<sessionId>/<exerciseCode>/`
/// 下的 `set<组号>_a<第几次尝试>_s<片段号>.mp4` + 同名 `.json`（关键点轨迹）。
/// 视频、轨迹与计划归属一并保留在本机，上传不是回放的前置条件。
class TrainingClip {
  const TrainingClip({
    required this.id,
    required this.sessionId,
    this.planTitle,
    this.ownerId,
    required this.exerciseCode,
    required this.exerciseName,
    required this.setIndex,
    required this.videoPath,
    required this.trackPath,
    required this.createdAt,
    this.errors = const {},
    this.uploaded = false,
    this.remoteId,
    this.remoteUrl,
  });

  final String id;
  final String sessionId;
  final String? planTitle;
  final String? ownerId; // null 表示旧版未记录归属，不能自动上传给当前账户。
  final String exerciseCode;
  final String exerciseName;
  final int setIndex;
  final String videoPath;
  final String trackPath;
  final DateTime createdAt;

  /// 本组错误记录：中文说法 → 出现的次数序号。复盘页据此选高亮关节。
  final Map<String, List<int>> errors;

  final bool uploaded;

  /// 上传成功后的服务端视频 id / 播放地址（字段口径待后端确认，宽松兼容）。
  final String? remoteId;
  final String? remoteUrl;

  TrainingClip copyWith({
    bool? uploaded,
    String? remoteId,
    String? remoteUrl,
  }) => TrainingClip(
    id: id,
    sessionId: sessionId,
    planTitle: planTitle,
    ownerId: ownerId,
    exerciseCode: exerciseCode,
    exerciseName: exerciseName,
    setIndex: setIndex,
    videoPath: videoPath,
    trackPath: trackPath,
    createdAt: createdAt,
    errors: errors,
    uploaded: uploaded ?? this.uploaded,
    remoteId: remoteId ?? this.remoteId,
    remoteUrl: remoteUrl ?? this.remoteUrl,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'session_id': sessionId,
    if (planTitle != null) 'plan_title': planTitle,
    if (ownerId != null) 'owner_id': ownerId,
    'exercise_code': exerciseCode,
    'exercise_name': exerciseName,
    'set_index': setIndex,
    'video_path': videoPath,
    'track_path': trackPath,
    'created_at': createdAt.toIso8601String(),
    'errors': errors,
    'uploaded': uploaded,
    if (remoteId != null) 'remote_id': remoteId,
    if (remoteUrl != null) 'remote_url': remoteUrl,
  };

  static TrainingClip? fromJson(Object? json, {String? basePath}) {
    if (json is! Map) return null;
    final id = json['id'],
        video = json['video_path'],
        track = json['track_path'];
    if (id is! String || video is! String || track is! String) return null;
    // iOS 升级/恢复后应用沙盒的绝对前缀可能变化；旧版保存的是完整路径。
    String inCurrentContainer(String path) {
      if (basePath == null) return path;
      const marker = '/training_videos/';
      final i = path.lastIndexOf(marker);
      if (i < 0) return path;
      final relative = path.substring(i + marker.length);
      if (relative.split('/').any((p) => p.isEmpty || p == '.' || p == '..')) {
        throw const FormatException('无效录像路径');
      }
      return '$basePath/$relative';
    }

    final errors = <String, List<int>>{};
    final rawErrors = json['errors'];
    if (rawErrors is Map) {
      for (final e in rawErrors.entries) {
        final reps = e.value;
        if (e.key is String && reps is List) {
          errors[e.key as String] = [
            for (final r in reps)
              if (r is num) r.toInt(),
          ];
        }
      }
    }
    return TrainingClip(
      id: id,
      sessionId: '${json['session_id'] ?? ''}',
      planTitle: json['plan_title'] as String?,
      ownerId: json['owner_id'] as String?,
      exerciseCode: '${json['exercise_code'] ?? ''}',
      exerciseName: '${json['exercise_name'] ?? ''}',
      setIndex: (json['set_index'] as num?)?.toInt() ?? 0,
      videoPath: inCurrentContainer(video),
      trackPath: inCurrentContainer(track),
      createdAt:
          DateTime.tryParse('${json['created_at']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      errors: errors,
      uploaded: json['uploaded'] == true,
      remoteId: json['remote_id'] as String?,
      remoteUrl: json['remote_url'] as String?,
    );
  }
}

/// 一次执行是一份录像。旧版没有计划名时，用此次实际录到的动作命名。
class TrainingVideoPlan {
  TrainingVideoPlan._(this.clips);
  final List<TrainingClip> clips;

  /// 旧版本机录像没有账号归属；可直接回放，但不参与账号的云端操作。
  bool get isDeviceArchive => clips.first.ownerId == null;
  String get title =>
      clips
          .map((c) => c.planTitle?.trim())
          .nonNulls
          .where((s) => s.isNotEmpty)
          .firstOrNull ??
      (actions.isEmpty ? '训练计划' : actions.join('、'));
  List<String> get actions => clips
      .map((c) => c.exerciseName.isNotEmpty ? c.exerciseName : c.exerciseCode)
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList();
  DateTime get date => clips.first.createdAt.toLocal();
  static List<TrainingVideoPlan> group(Iterable<TrainingClip> clips) {
    final groups = <(String?, bool, String), List<TrainingClip>>{};
    for (final c in clips) {
      (groups[(
                c.ownerId,
                c.sessionId.isEmpty,
                c.sessionId.isEmpty ? c.id : c.sessionId,
              )] ??=
              [])
          .add(c);
    }
    return [
      for (final list in groups.values)
        TrainingVideoPlan._(
          list..sort((a, b) {
            final order = a.createdAt.compareTo(b.createdAt);
            return order == 0 ? a.id.compareTo(b.id) : order;
          }),
        ),
    ]..sort((a, b) => b.date.compareTo(a.date));
  }
}

/// 训练录像的本地存储：目录组织 + 登记清单（manifest）。
///
/// 全部落在应用私有目录，不写相册、不暴露给其他 App。
class TrainingVideoStore {
  TrainingVideoStore({Future<Directory> Function()? rootDirectory})
    : _rootDirectory = rootDirectory ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _rootDirectory;

  Future<Directory> _base() async {
    final root = await _rootDirectory();
    final dir = Directory('${root.path}/training_videos');
    await dir.create(recursive: true);
    return dir;
  }

  /// 为一段新录像准备文件路径（按 session/动作/组组织），目录先建好。
  Future<({String videoPath, String trackPath})> prepareClipPaths({
    required String sessionId,
    required String exerciseCode,
    required int setIndex,
    required int attempt,
    required int segment,
  }) async {
    final base = await _base();
    final dir = Directory('${base.path}/$sessionId/$exerciseCode');
    await dir.create(recursive: true);
    final name =
        'set${setIndex}_a${attempt}_s${segment}_${DateTime.now().microsecondsSinceEpoch}';
    return (
      videoPath: '${dir.path}/$name.mp4',
      trackPath: '${dir.path}/$name.json',
    );
  }

  Future<File> _manifest() async => File('${(await _base()).path}/clips.json');

  Future<List<TrainingClip>> loadClips() async {
    final file = await _manifest();
    if (!await file.exists()) return [];
    final rows = jsonDecode(await file.readAsString()) as List;
    return [
      for (final row in rows)
        TrainingClip.fromJson(row, basePath: file.parent.path) ??
            (throw const FormatException('录像清单不完整')),
    ];
  }

  // 录像器、视频库和上传器可能是不同实例。同一 isolate 内串行读改写；
  // 损坏的旧清单抛错而不是覆写成空，读者只会看到完整的旧版或新版。
  static Future<void> _writeTail = Future.value();
  Future<void> _edit(void Function(List<TrainingClip>) change) {
    final work = _writeTail.then((_) async {
      final file = await _manifest();
      final clips = await loadClips();
      change(clips);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode([for (final c in clips) c.toJson()]),
        flush: true,
      );
      await temp.rename(file.path);
    });
    _writeTail = work.catchError((Object _) {});
    return work;
  }

  Future<void> addClip(TrainingClip clip) => _edit((clips) => clips.add(clip));
  Future<void> updateClip(TrainingClip clip) => _edit((clips) {
    final i = clips.indexWhere((c) => c.id == clip.id);
    if (i >= 0) clips[i] = clip;
  });

  // 同一文件的上传和用户删除互斥。进入临界区后重新读取登记。
  static final _operations = <String, Future<void>>{};
  Future<void> withClip(String path, Future<void> Function() operation) {
    final work = (_operations[path] ?? Future.value()).then((_) => operation());
    final tail = work.catchError((Object _) {});
    _operations[path] = tail;
    return work.whenComplete(() {
      if (identical(_operations[path], tail)) _operations.remove(path);
    });
  }

  Future<void> removeClip(String id) async {
    final clip = (await loadClips()).where((c) => c.id == id).firstOrNull;
    if (clip == null) return;
    for (final path in [clip.videoPath, clip.trackPath]) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
    await _edit((clips) => clips.removeWhere((c) => c.id == id));
  }

  Future<TrainingVideoPlan?> planForExecution(String id) async {
    final owner = AppSession.current?.id ?? '';
    final clips = await loadClips();
    if (owner != (AppSession.current?.id ?? '')) return null;
    return TrainingVideoPlan.group(
      clips.where((c) => c.sessionId == id && c.ownerId == owner),
    ).firstOrNull;
  }

  /// 按服务端视频 id 找本地登记（复盘页据此取轨迹与错误记录）。
  Future<TrainingClip?> clipByRemoteId(String remoteId) async {
    final clips = await loadClips();
    return clips.where((c) => c.remoteId == remoteId).firstOrNull;
  }
}

/// 训练录像上传：训练结束后把待上传的录像经契约接口上传。
///
/// 隐私红线：上传前重新向服务端确认 video_consent；确认失败（网络异常等）
/// 一律按未同意处理，本地保留待下次。失败不阻塞报告流程。
/// 保留策略：上传只是备份，不删除本机的计划回放。
class TrainingVideoUploader {
  TrainingVideoUploader({
    required this.store,
    Future<bool> Function()? confirmConsent,
    Future<Map<String, dynamic>> Function(String filePath)? upload,
  }) : _confirmConsent = confirmConsent ?? _defaultConfirmConsent,
       _upload = upload ?? _defaultUpload;

  final TrainingVideoStore store;
  final Future<bool> Function() _confirmConsent;
  final Future<Map<String, dynamic>> Function(String filePath) _upload;

  /// 用本机优先的设置确认授权；后端接口没上线时也能读到用户在本机同意的结果。
  static Future<bool> _defaultConfirmConsent() async {
    try {
      return (AppSession.current?.id.isNotEmpty ?? false) &&
          (await MemoryProvider.loadSettings()).videoConsent;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>> _defaultUpload(String filePath) =>
      VideoV1Api.instance.upload(filePath: filePath, videoConsent: true);

  bool _running = false;

  /// 上传所有待上传片段。任何失败都吞掉（本地保留），绝不向外抛。
  Future<void> uploadPending() async {
    if (_running) return;
    _running = true;
    try {
      final pending = (await store.loadClips())
          .where(
            (c) => !c.uploaded && c.ownerId == (AppSession.current?.id ?? ''),
          )
          .toList();
      if (pending.isEmpty) return;
      for (final item in pending) {
        try {
          await store.withClip(item.videoPath, () async {
            final clip = (await store.loadClips())
                .where((c) => c.id == item.id)
                .firstOrNull;
            if (clip == null ||
                clip.uploaded ||
                clip.ownerId == null ||
                clip.ownerId != (AppSession.current?.id ?? '') ||
                !await File(clip.videoPath).exists()) {
              return;
            }
            if (!await _confirmConsent() ||
                clip.ownerId != (AppSession.current?.id ?? '')) {
              return;
            }
            final data = await _upload(clip.videoPath);
            final id = _pickString(data, const ['id', 'videoId', 'video_id']);
            final url = _pickString(data, const [
              'url',
              'videoUrl',
              'video_url',
              'playUrl',
              'play_url',
              'fileUrl',
              'file_url',
            ]);
            if (id == null && url == null) return;
            await store.updateClip(
              clip.copyWith(uploaded: true, remoteId: id, remoteUrl: url),
            );
          });
        } catch (_) {
          /* 下次重试，本地视频不动。 */
        }
      }
    } catch (_) {
      // 清单读写失败等：静默保留现状。
    } finally {
      _running = false;
    }
  }

  static String? _pickString(Map<String, dynamic> data, List<String> keys) {
    for (final key in keys) {
      final value = data[key];
      if (value is String && value.isNotEmpty) return value;
      if (value is num) return '$value';
    }
    return null;
  }
}
