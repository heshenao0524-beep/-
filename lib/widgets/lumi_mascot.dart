import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// Lumi 动画吉祥物：移植自原型 lina-3d-ip.js。
/// 头、身体是分层原图（呼吸、头部弹簧倾斜、随机眨眼）；
/// 双臂 / 手 / 哑铃是 shaders/lumi_arms.frag 的实时 SDF 渲染，关节由弹簧平滑过渡。
/// 着色器或图层加载失败时退回静态姿态图，不会崩溃。
class LumiMedallion extends StatefulWidget {
  const LumiMedallion({
    super.key,
    this.pose = 'curl',
    this.size = 220,
    this.dark = false,
    this.glow,
    this.onTap,
  });

  /// curl / lateral / press / listen；cheer 等同 press。
  final String pose;
  final double size;

  /// 通话等深色舞台：描边与光晕换成暗色版。
  final bool dark;

  /// 听你说话时的蓝色光圈。null 表示 pose == listen 时自动打开。
  final bool? glow;

  /// 点击时给身体一个弹跳冲量。
  final VoidCallback? onTap;

  static const staticFiles = {
    'curl': 'lina-act-curl-r.png',
    'lateral': 'lina-act-lateral.png',
    'press': 'lina-act-press.png',
    'listen': 'lina-act-listen.png',
  };

  @override
  State<LumiMedallion> createState() => _LumiMedallionState();
}

String _resolvePose(String pose) => pose == 'cheer' ? 'press' : pose;

// ───────── 共享资源（着色器程序 + 三张图层只加载一次）─────────
class _LumiAssets {
  _LumiAssets(this.program, this.torso, this.headOpen, this.headBlink);
  final ui.FragmentProgram program;
  final ui.Image torso;
  final ui.Image headOpen;
  final ui.Image headBlink;

  static Future<_LumiAssets?>? _future;

  static Future<_LumiAssets?> load() => _future ??= _doLoad();

  static Future<_LumiAssets?> _doLoad() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(
        'shaders/lumi_arms.frag',
      );
      Future<ui.Image> img(String n) async {
        final data = await rootBundle.load('assets/lumi/$n');
        final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
        return (await codec.getNextFrame()).image;
      }

      return _LumiAssets(
        program,
        await img('lina-rig-torso.png'),
        await img('lina-rig-head-open.png'),
        await img('lina-rig-head-blink.png'),
      );
    } catch (e) {
      debugPrint('LumiMedallion: 动画资源加载失败，使用静态图：$e');
      _future = null;
      return null;
    }
  }
}

// ───────── 运动学 ─────────
List<double> _v(double a, double b, double c) => [a, b, c];

double _lerp(double a, double b, double t) => a + (b - a) * t;

double _smoothCycleWave(double p) {
  if (p < 0.44) {
    final u = p / 0.44;
    return 0.5 - 0.5 * math.cos(u * math.pi);
  }
  if (p < 0.54) return 1.0;
  if (p < 0.94) {
    final u = (p - 0.54) / 0.40;
    return 0.5 + 0.5 * math.cos(u * math.pi);
  }
  return 0.0;
}

class _Spring {
  _Spring(this.val);
  double val;
  double vel = 0;
  void step(double target, double k, double d, double dt) {
    final force = (target - val) * k;
    vel = (vel + force * dt) * math.exp(-d * dt);
    val += vel * dt;
  }
}

class _Vec3Spring {
  _Vec3Spring(this.pos);
  final List<double> pos;
  final List<double> vel = [0, 0, 0];
  void step(List<double> target, double k, double d, double dt) {
    for (var i = 0; i < 3; i++) {
      final f = (target[i] - pos[i]) * k;
      vel[i] = (vel[i] + f * dt) * math.exp(-d * dt);
      pos[i] += vel[i] * dt;
    }
  }
}

class _Joints {
  _Joints(
    this.shL,
    this.elL,
    this.wrL,
    this.dirL,
    this.shR,
    this.elR,
    this.wrR,
    this.dirR,
  );
  final List<double> shL, elL, wrL, dirL, shR, elR, wrR, dirR;
}

class _Rig {
  _Rig(this.random) {
    nextBlinkAt = 1900 + random.nextDouble() * 2500;
  }
  final math.Random random;

  String mode = 'curl';
  double timeSec = 0;

  double nextBlinkAt = 0;
  double blinkStartAt = -1;
  bool doubleBlink = false;

  final headTilt = _Spring(0);
  final bodyY = _Spring(0);

  final elL = _Vec3Spring(_v(-0.39, -0.54, 0.08));
  final wrL = _Vec3Spring(_v(-0.45, -0.22, 0.24));
  final dirL = _Vec3Spring(_v(0.92, 0.26, 0.26));
  final elR = _Vec3Spring(_v(0.39, -0.58, 0.04));
  final wrR = _Vec3Spring(_v(0.48, -0.54, 0.16));
  final dirR = _Vec3Spring(_v(0.88, -0.34, -0.30));

  double breath = 0.5;
  double blinkAlpha = 0;
  late _Joints joints = _Joints(
    _v(-0.285, -0.435, -0.02),
    elL.pos,
    wrL.pos,
    dirL.pos,
    _v(0.285, -0.435, -0.02),
    elR.pos,
    wrR.pos,
    dirR.pos,
  );

  void update(double nowMs, double dt) {
    timeSec += dt;
    final t = timeSec;
    final mode = this.mode;

    breath = 0.5 + 0.5 * math.sin(t * 1.65);

    var alpha = 0.0;
    if (blinkStartAt < 0 && nowMs >= nextBlinkAt) {
      blinkStartAt = nowMs;
      doubleBlink = random.nextDouble() < 0.20;
    }
    if (blinkStartAt > 0) {
      final el = nowMs - blinkStartAt;
      if (el < 90) {
        alpha = el / 90;
      } else if (el < 240) {
        alpha = 1.0 - (el - 90) / 150;
      } else if (doubleBlink) {
        doubleBlink = false;
        blinkStartAt = nowMs + 75;
      } else {
        blinkStartAt = -1;
        nextBlinkAt = nowMs + 2600 + random.nextDouble() * 3200;
      }
    }
    blinkAlpha = alpha.clamp(0.0, 1.0);

    final shY = -0.435 + (breath - 0.5) * 0.012;
    final shL = _v(-0.285, shY, -0.02);
    final shR = _v(0.285, shY, -0.02);

    var tgtTilt = math.sin(t * 0.75) * 0.018;
    var tgtBodyY = (breath - 0.5) * 0.012;

    late List<double> tElL, tWrL, tDirL, tElR, tWrR, tDirR;

    if (mode == 'curl') {
      final wave = math.cos(t * 2.15);
      final cL = math.pow(0.5 + 0.5 * wave, 1.15).toDouble();
      final cR = math.pow(0.5 - 0.5 * wave, 1.15).toDouble();

      tgtTilt += (cL - cR) * 0.022;
      tgtBodyY += math.max(cL, cR) * 0.008;

      tElL = _v(-0.39, _lerp(-0.58, -0.53, cL), _lerp(0.04, 0.10, cL));
      tWrL = _v(
        _lerp(-0.49, -0.45, cL),
        _lerp(-0.55, -0.21, cL),
        _lerp(0.16, 0.25, cL),
      );
      tDirL = _v(_lerp(0.86, 0.93, cL), _lerp(0.36, 0.25, cL), 0.26);

      tElR = _v(0.39, _lerp(-0.58, -0.53, cR), _lerp(0.04, 0.10, cR));
      tWrR = _v(
        _lerp(0.49, 0.45, cR),
        _lerp(-0.55, -0.21, cR),
        _lerp(0.16, 0.25, cR),
      );
      tDirR = _v(_lerp(0.86, 0.93, cR), _lerp(-0.36, -0.25, cR), -0.26);
    } else if (mode == 'lateral') {
      final lift = _smoothCycleWave((t / 3.2) % 1.0);
      tgtBodyY += lift * 0.010;

      tElL = _v(_lerp(-0.39, -0.53, lift), _lerp(-0.58, -0.41, lift), 0.02);
      tWrL = _v(
        _lerp(-0.48, -0.73, lift),
        _lerp(-0.56, -0.42, lift),
        _lerp(0.14, 0.08, lift),
      );
      tDirL = _v(
        _lerp(0.84, 0.16, lift),
        _lerp(0.35, 0.08, lift),
        _lerp(0.40, 0.98, lift),
      );

      tElR = _v(_lerp(0.39, 0.53, lift), _lerp(-0.58, -0.41, lift), 0.02);
      tWrR = _v(
        _lerp(0.48, 0.73, lift),
        _lerp(-0.56, -0.42, lift),
        _lerp(0.14, 0.08, lift),
      );
      tDirR = _v(
        _lerp(0.84, 0.16, lift),
        _lerp(-0.35, -0.08, lift),
        _lerp(-0.40, -0.98, lift),
      );
    } else if (mode == 'press') {
      final press = _smoothCycleWave((t / 3.2) % 1.0);
      tgtBodyY += press * 0.014;

      tElL = _v(_lerp(-0.53, -0.45, press), _lerp(-0.45, -0.14, press), 0.03);
      tWrL = _v(_lerp(-0.58, -0.48, press), _lerp(-0.15, 0.18, press), 0.08);
      tDirL = _v(0.97, 0.08, 0.20);

      tElR = _v(_lerp(0.53, 0.45, press), _lerp(-0.45, -0.14, press), 0.03);
      tWrR = _v(_lerp(0.58, 0.48, press), _lerp(-0.15, 0.18, press), 0.08);
      tDirR = _v(0.97, -0.08, -0.20);
    } else {
      tgtTilt = -0.075 + math.sin(t * 1.3) * 0.015;
      tElL = _v(-0.38, -0.58, 0.03);
      tWrL = _v(-0.47, -0.56, 0.15);
      tDirL = _v(0.86, 0.34, 0.35);

      tElR = _v(0.38, -0.58, 0.03);
      tWrR = _v(0.47, -0.56, 0.15);
      tDirR = _v(0.86, -0.34, -0.35);
    }

    headTilt.step(tgtTilt, 24, 8.5, dt);
    bodyY.step(tgtBodyY, 34, 9.2, dt);

    const kArm = 38.0;
    const dArm = 10.5;
    elL.step(tElL, kArm, dArm, dt);
    wrL.step(tWrL, kArm, dArm, dt);
    dirL.step(tDirL, kArm, dArm, dt);
    elR.step(tElR, kArm, dArm, dt);
    wrR.step(tWrR, kArm, dArm, dt);
    dirR.step(tDirR, kArm, dArm, dt);

    joints = _Joints(
      shL,
      elL.pos,
      wrL.pos,
      dirL.pos,
      shR,
      elR.pos,
      wrR.pos,
      dirR.pos,
    );
  }
}

// ───────── State ─────────
class _Repaint extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _LumiMedallionState extends State<LumiMedallion>
    with SingleTickerProviderStateMixin {
  final _rig = _Rig(math.Random());
  final _repaint = _Repaint();
  late final Ticker _ticker;
  _LumiAssets? _assets;
  Duration _last = Duration.zero;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _rig.mode = _resolvePose(widget.pose);
    _ticker = createTicker(_onTick);
    unawaited(
      _LumiAssets.load().then((a) {
        if (_disposed || !mounted || a == null) return;
        setState(() => _assets = a);
        _ticker.start();
      }),
    );
  }

  @override
  void didUpdateWidget(covariant LumiMedallion old) {
    super.didUpdateWidget(old);
    _rig.mode = _resolvePose(widget.pose);
  }

  void _onTick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.001, 0.05);
    _last = elapsed;
    _rig.update(elapsed.inMicroseconds / 1000.0, dt);
    _repaint.ping();
  }

  void _handleTap() {
    _rig.bodyY.vel += 0.14;
    widget.onTap?.call();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final pose = _resolvePose(widget.pose);
    final glow = widget.glow ?? pose == 'listen';

    final List<BoxShadow> shadows;
    final Color border;
    if (glow) {
      border = const Color(0xFF93C5FD);
      shadows = const [
        BoxShadow(color: Color(0x263B82F6), spreadRadius: 5),
        BoxShadow(
          color: Color(0x2E2563EB),
          blurRadius: 28,
          offset: Offset(0, 12),
        ),
      ];
    } else if (widget.dark) {
      border = const Color(0xEBFFFFFF);
      shadows = const [
        BoxShadow(color: Color(0x408EC5FC), blurRadius: 46),
        BoxShadow(
          color: Color(0x66000000),
          blurRadius: 36,
          offset: Offset(0, 16),
        ),
      ];
    } else {
      border = Colors.white;
      shadows = const [
        BoxShadow(
          color: Color(0x14122444),
          blurRadius: 22,
          offset: Offset(0, 8),
        ),
        BoxShadow(
          color: Color(0x0A122444),
          blurRadius: 6,
          offset: Offset(0, 2),
        ),
      ];
    }

    final assets = _assets;
    final Widget content = assets == null
        ? _StaticFallback(pose: pose)
        : CustomPaint(
            painter: _LumiPainter(_rig, assets, _repaint),
            size: Size.square(size),
          );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _handleTap,
      child: RepaintBoundary(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFFF6FAFF),
            border: Border.all(color: border, width: 2.5),
            boxShadow: shadows,
          ),
          child: ClipOval(child: content),
        ),
      ),
    );
  }
}

class _StaticFallback extends StatelessWidget {
  const _StaticFallback({required this.pose});
  final String pose;

  @override
  Widget build(BuildContext context) {
    final file =
        LumiMedallion.staticFiles[pose] ?? LumiMedallion.staticFiles['curl']!;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 280),
      child: Image.asset(
        'assets/lumi/$file',
        key: ValueKey(file),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const SizedBox.expand(),
      ),
    );
  }
}

// ───────── Painter ─────────
class _LumiPainter extends CustomPainter {
  _LumiPainter(this.rig, this.assets, Listenable repaint)
    : super(repaint: repaint) {
    _back = assets.program.fragmentShader();
    _front = assets.program.fragmentShader();
  }

  final _Rig rig;
  final _LumiAssets assets;
  late final ui.FragmentShader _back;
  late final ui.FragmentShader _front;

  void _armPass(
    Canvas canvas,
    ui.FragmentShader s,
    double layer,
    double rigSize,
  ) {
    final j = rig.joints;
    var i = 0;
    s.setFloat(i++, rigSize);
    s.setFloat(i++, rigSize);
    s.setFloat(i++, layer);
    for (final v in [j.shL, j.elL, j.wrL, j.dirL, j.shR, j.elR, j.wrR, j.dirR]) {
      s.setFloat(i++, v[0]);
      s.setFloat(i++, v[1]);
      s.setFloat(i++, v[2]);
    }
    canvas.drawRect(Rect.fromLTWH(0, 0, rigSize, rigSize), Paint()..shader = s);
  }

  void _drawImage(Canvas canvas, ui.Image img, Rect dst, Paint paint) {
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      dst,
      paint,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final cx = w / 2;
    final cy = size.height / 2;
    final radius = math.min(size.width, size.height) / 2;

    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: Offset(cx, cy), radius: radius)),
    );

    // 摄影棚径向背景 #F8FAFE -> #ECF1F8
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset(cx, cy),
          radius,
          const [Color(0xFFF8FAFE), Color(0xFFECF1F8)],
          null,
          TileMode.clamp,
          null,
          Offset(cx, cy * 0.82),
          radius * 0.08,
        ),
    );

    final rigSize = (w * 0.86).roundToDouble();
    final rigLeft = cx - rigSize * 0.5;
    final rigTop = cy - rigSize * 0.46 - rig.bodyY.val * rigSize * 0.5;
    final imgPaint = Paint()..filterQuality = FilterQuality.medium;

    // 1) 后层手臂
    canvas.save();
    canvas.translate(rigLeft, rigTop);
    _armPass(canvas, _back, 0.0, rigSize);
    canvas.restore();

    // 2) 躯干（呼吸）
    canvas.save();
    canvas.translate(cx, rigTop + rigSize * 0.96);
    canvas.scale(
      1.0 + (rig.breath - 0.5) * 0.012,
      1.0 + (rig.breath - 0.5) * 0.010,
    );
    _drawImage(
      canvas,
      assets.torso,
      Rect.fromLTWH(-rigSize * 0.5, -rigSize * 0.96, rigSize, rigSize),
      imgPaint,
    );
    canvas.restore();

    // 3) 头（颈部为轴心，弹簧倾斜 + 眨眼）
    canvas.save();
    canvas.translate(cx, rigTop + rigSize * (344 / 560));
    canvas.rotate(rig.headTilt.val);
    final headRect = Rect.fromLTWH(
      -rigSize * 0.5,
      -rigSize * (344 / 560),
      rigSize,
      rigSize,
    );
    _drawImage(canvas, assets.headOpen, headRect, imgPaint);
    if (rig.blinkAlpha > 0.02) {
      _drawImage(
        canvas,
        assets.headBlink,
        headRect,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..color = Color.fromRGBO(255, 255, 255, rig.blinkAlpha),
      );
    }
    canvas.restore();

    // 4) 前层手臂
    canvas.save();
    canvas.translate(rigLeft, rigTop);
    _armPass(canvas, _front, 1.0, rigSize);
    canvas.restore();

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LumiPainter old) =>
      old.rig != rig || old.assets != assets;
}
