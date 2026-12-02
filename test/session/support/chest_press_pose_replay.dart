import 'dart:math' as math;

/// 合成 50 fps 的 COCO 关键点，不读摄像头，不构造任何 SDK 判定或次数。
/// 同一组坐姿推胸：第一次右侧晚 0.55 秒推出，第二次两侧同时推出。
Map<String, dynamic> chestPressPose(int index) {
  final t = index / 50;
  final sinceStart = t - 1.6; // 先让 SDK 建立静止基线。
  final cycle = sinceStart % 5.6;
  final x = List.filled(17, 500.0), y = List.filled(17, 300.0);
  for (final (side, shoulder, elbow, wrist) in [(-1, 5, 7, 9), (1, 6, 8, 10)]) {
    final delay = side == 1 && sinceStart < 5.6 ? .55 : 0.0;
    final reach = sinceStart < 0
        ? 0.0
        : math.min(
            (cycle - delay).clamp(0.0, 1.0),
            ((3.7 - cycle) / 1.4).clamp(0.0, 1.0),
          );
    final distance = 70 + 150 * reach;
    final angle = 100 + 78 * reach;
    x[shoulder] = 500 + side * 100.0;
    y[shoulder] = y[wrist] = 400;
    x[wrist] = x[shoulder] + side * distance;
    x[elbow] = (x[shoulder] + x[wrist]) / 2;
    y[elbow] = 400 + distance / (2 * math.tan(angle * math.pi / 360));
  }
  x[3] = 400;
  x[4] = 600;
  y[3] = y[4] = 340;
  x[11] = 420;
  x[12] = 580;
  y[11] = y[12] = 650;
  return {
    'frame_index': index,
    'timestamp_sec': t,
    'image_shape': [1000, 1000],
    'people': [
      {
        'track_id': 1,
        'confidence': 1.0,
        'keypoints': {'x': x, 'y': y, 'visible': List.filled(17, 1.0)},
      },
    ],
  };
}
