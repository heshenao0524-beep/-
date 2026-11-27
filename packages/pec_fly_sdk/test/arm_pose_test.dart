// Pin armPose() to hand-computed projections. The legacy _arm_pose projects each of 4 shoulder-relative
// elbow/wrist vectors onto the locked axis and its perpendicular, divided by width, flattened to 8.
import 'package:pec_fly_sdk/src/evaluator/geometry.dart';
import 'package:pec_fly_sdk/src/numeric/scalars.dart';
import 'package:test/test.dart';

void main() {
  test('axis-aligned arm projects to plain coordinate differences / width', () {
    // Axis = +x (ax=1, ay=0) so perpendicular = (0, 1): along-axis = dx/width, along-perp = dy/width.
    const axis = Vec2(1, 0);
    const width = 10.0;
    final arm = <Vec2>[
      const Vec2(100, 100), // left shoulder (idx0)
      const Vec2(130, 120), // left elbow (idx1): d=(30,20)
      const Vec2(150, 90), // left wrist (idx2): d=(50,-10)
      const Vec2(200, 100), // right shoulder (idx3)
      const Vec2(170, 120), // right elbow (idx4): d=(-30,20)
      const Vec2(150, 90), // right wrist (idx5): d=(-50,-10)
    ];
    final p = armPose(arm, axis, width);
    expect(p, hasLength(8));
    expect(p[0], closeTo(3.0, 1e-12)); // left elbow along axis 30/10
    expect(p[1], closeTo(2.0, 1e-12)); // left elbow perp 20/10
    expect(p[2], closeTo(5.0, 1e-12)); // left wrist 50/10
    expect(p[3], closeTo(-1.0, 1e-12)); // -10/10
    expect(p[4], closeTo(-3.0, 1e-12)); // right elbow -30/10
    expect(p[5], closeTo(2.0, 1e-12));
    expect(p[6], closeTo(-5.0, 1e-12));
    expect(p[7], closeTo(-1.0, 1e-12));
  });

  test('rotated axis projects along the axis and its left-perpendicular', () {
    // Axis at 90 deg: (ax,ay)=(0,1), perpendicular=(-ay,ax)=(-1,0).
    // along-axis = v.x*0 + v.y*1 = v.y ; along-perp = v.x*(-1)+v.y*0 = -v.x. Divided by width=1.
    const axis = Vec2(0, 1);
    final arm = <Vec2>[
      const Vec2(0, 0),
      const Vec2(7, 3), // left elbow d=(7,3) -> along=3, perp=-7
      const Vec2(0, 0),
      const Vec2(0, 0),
      const Vec2(0, 0),
      const Vec2(0, 0),
    ];
    final p = armPose(arm, axis, 1.0);
    expect(p[0], closeTo(3.0, 1e-12));
    expect(p[1], closeTo(-7.0, 1e-12));
  });
}
