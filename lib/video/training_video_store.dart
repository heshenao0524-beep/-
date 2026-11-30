import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../api/v1/video_v1_api.dart';
import '../memory/memory_provider.dart';

/// 一段已收尾的训练录像（本地登记）。
///
/// 文件组织：`<应用私有目录>/training_videos/<sessionId>/<exerciseCode>/`
/// 下的 `set<组号>_a<第几次尝试>_s<片段号>.mp4` + 同名 `.json`（关键点轨迹）。
/// 上传成功后 mp4 清理，轨迹 JSON 与登记保留，供复盘页按错误高亮关节。
class TrainingClip {
  const TrainingClip({
    required this.id,
    required this.sessionId,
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

  TrainingClip copyWith({bool? uploaded, String? remoteId, String? remoteUrl}) =>
      TrainingClip(
        id: id,
        sessionId: sessionId,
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

  static TrainingClip? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], video = json['video_path'], track = json['track_path'];
    if (id is! String || video is! String || track is! String) return null;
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
      exerciseCode: '${json['exercise_code'] ?? ''}',
      exerciseName: '${json['exercise_name'] ?? ''}',
      setIndex: (json['set_index'] as num?)?.toInt() ?? 0,
      videoPath: video,
      trackPath: track,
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
    final name = 'set${setIndex}_a${attempt}_s$segment';
    return (
      videoPath: '${dir.path}/$name.mp4',
      trackPath: '${dir.path}/$name.json',
    );
  }

  Future<File> _manifest() async => File('${(await _base()).path}/clips.json');

  /// 读登记清单。文件缺失或损坏时返回空列表，不抛异常。
  Future<List<TrainingClip>> loadClips() async {
    try {
      final file = await _manifest();
      if (!await file.exists()) return [];
      final json = jsonDecode(await file.readAsString());
      if (json is! List) return [];
      return [
        for (final item in json) ?TrainingClip.fromJson(item),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveClips(List<TrainingClip> clips) async {
    final file = await _manifest();
    await file.writeAsString(
      jsonEncode([for (final c in clips) c.toJson()]),
      flush: true,
    );
  }

  Future<void> addClip(TrainingClip clip) async {
    final clips = await loadClips();
    clips.add(clip);
    await _saveClips(clips);
  }

  Future<void> updateClip(TrainingClip clip) async {
    final clips = await loadClips();
    final index = clips.indexWhere((c) => c.id == clip.id);
    if (index < 0) return;
    clips[index] = clip;
    await _saveClips(clips);
  }

  /// 删除登记并清理本地文件（视频 + 轨迹）。文件删除失败不影响登记移除。
  Future<void> removeClip(String id) async {
    final clips = await loadClips();
    final clip = clips.where((c) => c.id == id).firstOrNull;
    clips.removeWhere((c) => c.id == id);
    await _saveClips(clips);
    if (clip == null) return;
    for (final path in [clip.videoPath, clip.trackPath]) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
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
/// 保留策略：上传成功即删除本地 mp4，轨迹 JSON 与登记保留供复盘高亮。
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
      return (await MemoryProvider.loadSettings()).videoConsent;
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
          .where((c) => !c.uploaded)
          .toList();
      if (pending.isEmpty) return;
      // 再次确认 consent：未同意或确认失败都不发上传请求。
      if (!await _confirmConsent()) return;
      for (final clip in pending) {
        try {
          if (!await File(clip.videoPath).exists()) {
            // 视频文件已丢失：清掉登记，避免永远卡在待上传。
            await store.removeClip(clip.id);
            continue;
          }
          final data = await _upload(clip.videoPath);
          await store.updateClip(
            clip.copyWith(
              uploaded: true,
              remoteId: _pickString(data, const ['id', 'videoId', 'video_id']),
              remoteUrl: _pickString(data, const [
                'url',
                'videoUrl',
                'video_url',
                'playUrl',
                'play_url',
                'fileUrl',
                'file_url',
              ]),
            ),
          );
          // 上传成功：本地 mp4 可清理；轨迹 JSON 保留（复盘高亮要用）。
          try {
            await File(clip.videoPath).delete();
          } catch (_) {}
        } catch (_) {
          // 单个片段失败：保留待下次训练结束再试，不影响其余片段。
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