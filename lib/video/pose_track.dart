import 'package:pec_fly_sdk/pec_fly_sdk.dart' show jointsForError;

/// COCO-17 关键点命名，与识别流（PosePerson.points，x/y/confidence 三元组）
/// 的下标一一对应。复盘骨骼线按这套命名取关节。
const List<String> kCocoJointNames = [
  'nose',
  'left_eye',
  'right_eye',
  'left_ear',
  'right_ear',
  'left_shoulder',
  'right_shoulder',
  'left_elbow',
  'right_elbow',
  'left_wrist',
  'right_wrist',
  'left_hip',
  'right_hip',
  'left_knee',
  'right_knee',
  'left_ankle',
  'right_ankle',
];

/// 关节名 → 关键点下标。
final Map<String, int> kCocoJointIndex = {
  for (var i = 0; i < kCocoJointNames.length; i++) kCocoJointNames[i]: i,
};

/// COCO 骨骼连线（关节名对）。复盘回放只画这些边；实时指导页绝不渲染。
const List<(String, String)> kSkeletonEdges = [
  ('left_shoulder', 'right_shoulder'),
  ('left_shoulder', 'left_elbow'),
  ('left_elbow', 'left_wrist'),
  ('right_shoulder', 'right_elbow'),
  ('right_elbow', 'right_wrist'),
  ('left_shoulder', 'left_hip'),
  ('right_shoulder', 'right_hip'),
  ('left_hip', 'right_hip'),
  ('left_hip', 'left_knee'),
  ('left_knee', 'left_ankle'),
  ('right_hip', 'right_knee'),
  ('right_knee', 'right_ankle'),
  ('left_ear', 'left_shoulder'),
  ('right_ear', 'right_shoulder'),
  ('nose', 'left_eye'),
  ('nose', 'right_eye'),
  ('left_eye', 'left_ear'),
  ('right_eye', 'right_ear'),
];

/// 一帧姿态轨迹：时间戳（相对本段录像起点，秒）+ 17 个关键点（x/y/置信度，
/// 正立分析图像像素坐标）+ 分析图像尺寸（用于按视频画面归一化映射）。
class PoseTrackFrame {
  const PoseTrackFrame({
    required this.tSec,
    required this.width,
    required this.height,
    required this.points,
  });

  final double tSec;
  final int width;
  final int height;

  /// 51 个数：第 i 个关节为 points[i*3]=x、[i*3+1]=y、[i*3+2]=置信度(0..1)。
  final List<double> points;

  Map<String, dynamic> toJson() => {
    't': tSec,
    'w': width,
    'h': height,
    'p': points,
  };

  static PoseTrackFrame? fromJson(Object? json) {
    if (json is! Map) return null;
    final t = json['t'], w = json['w'], h = json['h'], p = json['p'];
    if (t is! num || w is! num || h is! num || p is! List || p.length != 51) {
      return null;
    }
    if (w <= 0 || h <= 0) return null;
    final points = <double>[];
    for (final v in p) {
      if (v is! num || !v.isFinite) return null;
      points.add(v.toDouble());
    }
    return PoseTrackFrame(
      tSec: t.toDouble(),
      width: w.toInt(),
      height: h.toInt(),
      points: points,
    );
  }
}

/// 一段录像对应的关键点轨迹（与 mp4 同名 JSON 落盘）。
///
/// 时间戳使用相机采集时钟（captureTimestampNs）相对本段第一帧的偏移，
/// 与识别计数共用同一时钟，不受系统时间调整影响。
class PoseTrack {
  const PoseTrack({
    required this.exerciseCode,
    required this.exerciseName,
    required this.setIndex,
    required this.frames,
    this.version = 1,
  });

  final int version;
  final String exerciseCode;
  final String exerciseName;
  final int setIndex;
  final List<PoseTrackFrame> frames;

  Map<String, dynamic> toJson() => {
    'version': version,
    'exercise_code': exerciseCode,
    'exercise_name': exerciseName,
    'set_index': setIndex,
    'frames': [for (final f in frames) f.toJson()],
  };

  /// 解析轨迹 JSON。结构不合法时返回 null（复盘页降级为纯视频回放）。
  static PoseTrack? fromJson(Object? json) {
    if (json is! Map) return null;
    final code = json['exercise_code'], name = json['exercise_name'];
    final setIndex = json['set_index'], frames = json['frames'];
    if (code is! String || frames is! List) return null;
    final parsed = <PoseTrackFrame>[];
    for (final f in frames) {
      final frame = PoseTrackFrame.fromJson(f);
      if (frame != null) parsed.add(frame);
    }
    return PoseTrack(
      version: (json['version'] as num?)?.toInt() ?? 1,
      exerciseCode: code,
      exerciseName: name is String ? name : '',
      setIndex: setIndex is num ? setIndex.toInt() : 0,
      frames: parsed,
    );
  }

  /// 按播放进度取姿态帧：不晚于 [seconds] 的最近一帧（二分查找）。
  ///
  /// 播放位置在第一帧之前时取第一帧（录像起点略早于首个姿态帧）；
  /// 超出最后一帧 [maxGapSec] 之后返回 null（画面里已没有人，不画骨骼）。
  PoseTrackFrame? frameAt(double seconds, {double maxGapSec = 0.8}) {
    if (frames.isEmpty) return null;
    if (seconds <= frames.first.tSec) return frames.first;
    if (seconds > frames.last.tSec + maxGapSec) return null;
    var lo = 0, hi = frames.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (frames[mid].tSec <= seconds) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return frames[lo];
  }
}

/// 教练错误记录（中文说法）→ SDK 规则 ID。
///
/// 教练观察里的错误类型是中文标签（见 SdkPerceptionAdapter.errorLabel），
/// 关节映射按规则 ID 查询，这里做反向对照；未收录的说法不臆造关节。
const Map<String, List<String>> kErrorLabelToCodes = {
  '回位不到位': ['return_range'],
  '双手不同步': ['bilateral_sync'],
  '节奏太快': ['tempo'],
  '双肩不平': ['shoulder_tilt'],
  '耸肩': ['shoulder_shrug'],
  '打开幅度不够': ['open_range'],
  '夹紧不够': ['close_range'],
  '手肘高度不对': ['elbow_height_open'],
  '手肘弯太多': ['elbow_flexion_compensation'],
};

/// 按本组错误记录选出要高亮的关节集合（COCO 命名）。
///
/// [errors] 的键可能是中文说法（教练记录）或规则 ID（直连 SDK），两种都认。
/// 「塌腕」来自腕部模型、不在规则映射里，按腕部关节处理。
/// 查不到的错误返回空贡献——宁可不高亮，也不画错关节。
Set<String> jointsForRecordedErrors(
  Iterable<String> errors, {
  Map<String, List<String>>? overrides,
}) {
  final joints = <String>{};
  for (final error in errors) {
    if (error == '塌腕') {
      joints.addAll(const ['left_wrist', 'right_wrist']);
      continue;
    }
    final codes = kErrorLabelToCodes[error] ?? [error];
    for (final code in codes) {
      joints.addAll(jointsForError(code, overrides: overrides));
    }
  }
  return joints;
}