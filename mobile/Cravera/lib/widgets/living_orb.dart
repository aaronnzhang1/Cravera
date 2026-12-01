import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import 'cravera_logo.dart';

/// Home's orb as a thing with depth (Home v2, 2026-11-30): the sphere floats
/// above a "floor" that carries its shadow and spreading ripples, a halo
/// breathes behind it, and two tilted orbit rings each carry a small light
/// that passes behind the sphere and comes back in front of it.
///
/// Decoration only: hidden from screen readers, taps pass through, and it
/// holds still when the system asks for less motion.
class LivingOrb extends StatefulWidget {
  /// The sphere's diameter. The whole widget is [extent] of it.
  final double size;
  const LivingOrb({super.key, required this.size});

  /// How much room the orb takes for a sphere of [size]: wide enough for the
  /// orbit rings, and as tall as the rings Home had before, so nothing else
  /// on the screen moves.
  static Size extent(double size) => Size(size * 2.5, size * 1.7);

  @override
  State<LivingOrb> createState() => _LivingOrbState();
}

class _LivingOrbState extends State<LivingOrb> with SingleTickerProviderStateMixin {
  /// One clock for everything, so the whole picture loops without a jump:
  /// each motion below runs a whole number of times per turn of it.
  late final AnimationController _clock = AnimationController(vsync: this, duration: const Duration(seconds: 18));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.stop();
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final box = LivingOrb.extent(size);
    final scene = _Scene(size: size, box: box);
    return IgnorePointer(
      child: ExcludeSemantics(
        // In a space narrower than the orbits (a small split-screen window),
        // the whole picture shrinks to fit and stays centred, rather than
        // being squeezed and drawn off to one side.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox.fromSize(
            size: box,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // Behind the sphere: the halo, the floor, the far half of each orbit.
                Positioned.fill(
                  child: RepaintBoundary(child: CustomPaint(painter: _OrbitPainter(_clock, scene, front: false))),
                ),
                AnimatedBuilder(
                  animation: _clock,
                  // Built once; only its place changes per frame.
                  child: CraveraLogo(size: size),
                  builder: (context, orb) =>
                      Positioned(left: scene.center.dx - size / 2, top: scene.center.dy - size / 2 - scene.lift(_clock.value) * size * 0.06, child: orb!),
                ),
                // In front of it: the near half of each orbit, and a light on its way past.
                Positioned.fill(
                  child: RepaintBoundary(child: CustomPaint(painter: _OrbitPainter(_clock, scene, front: true))),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One orbit: an ellipse (a circle seen from above at an angle), rolled a
/// little, with a light going round it.
class _Orbit {
  /// Half the ellipse's width, as a share of the sphere's diameter.
  final double reach;

  /// How flat the circle looks: 1 seen from above, 0 seen edge on.
  final double tilt;

  /// The ellipse's roll, in radians.
  final double roll;

  /// Turns per turn of the clock (negative goes the other way), and where it starts.
  final int turns;
  final double phase;
  final Color light;
  final double lightSize;
  final Color line;
  const _Orbit({
    required this.reach,
    required this.tilt,
    required this.roll,
    required this.turns,
    required this.phase,
    required this.light,
    required this.lightSize,
    required this.line,
  });
}

/// Where everything sits for a sphere of [size] in a [box].
class _Scene {
  final double size;
  final Size box;
  const _Scene({required this.size, required this.box});

  /// The sphere's resting centre: a little above the middle, leaving room for the floor.
  Offset get center => Offset(box.width / 2, box.height * 0.44);

  /// The point on the floor under the sphere.
  Offset get floor => Offset(box.width / 2, center.dy + size * 0.66);

  /// 0 at rest, 1 at the top of the float; three floats per turn of the clock.
  double lift(double t) => (math.sin(t * 2 * math.pi * 3) + 1) / 2;

  static const clay = Color(0xFFC98B6B);
  // Light enough to read as a light, green enough to show on the cream page.
  static const pale = Color(0xFFA9C47C);

  /// The phases put both lights in front of the sphere at rest, so the still
  /// picture (less motion) shows them.
  static const orbits = [
    _Orbit(reach: 1.16, tilt: 0.30, roll: -0.20, turns: 2, phase: 0.12, light: clay, lightSize: 0.055, line: AppColors.accent),
    _Orbit(reach: 0.98, tilt: 0.40, roll: 0.44, turns: -1, phase: 0.30, light: pale, lightSize: 0.038, line: clay),
  ];
}

class _OrbitPainter extends CustomPainter {
  final Animation<double> clock;
  final _Scene scene;

  /// The layer in front of the sphere, or the one behind it.
  final bool front;
  _OrbitPainter(this.clock, this.scene, {required this.front}) : super(repaint: clock);

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    final s = scene.size;
    if (!front) {
      _halo(canvas, t, s);
      _floor(canvas, t, s);
    }
    for (final orbit in _Scene.orbits) {
      _orbit(canvas, orbit, t, s);
    }
  }

  /// A soft light behind the sphere that swells as the sphere rises.
  void _halo(Canvas canvas, double t, double s) {
    final breath = scene.lift(t);
    final radius = s * (0.82 + 0.07 * breath);
    final rect = Rect.fromCircle(center: scene.center, radius: radius);
    canvas.drawCircle(
      scene.center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            AppColors.accentLight.withValues(alpha: 0.34 + 0.14 * breath),
            AppColors.accentLight.withValues(alpha: 0.12),
            AppColors.accentLight.withValues(alpha: 0),
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(rect),
    );
  }

  /// The floor: ripples spreading from under the sphere, and its shadow,
  /// which shrinks and fades as the sphere rises.
  void _floor(Canvas canvas, double t, double s) {
    for (final start in const [0.0, 0.5]) {
      // Four ripples per turn of the clock from each start.
      final u = (t * 4 + start) % 1;
      final rx = s * (0.42 + 0.78 * u);
      canvas.drawOval(
        Rect.fromCenter(center: scene.floor, width: rx * 2, height: rx * 2 * 0.24),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = AppColors.accent.withValues(alpha: 0.38 * (1 - u)),
      );
    }
    final lift = scene.lift(t);
    final rx = s * 0.40 * (1 - 0.18 * lift);
    canvas.drawOval(
      Rect.fromCenter(center: scene.floor, width: rx * 2, height: rx * 2 * 0.17),
      Paint()
        ..color = AppColors.textPrimary.withValues(alpha: 0.30 * (1 - 0.35 * lift))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.045),
    );
  }

  /// One orbit's line and light, for this layer: the far half behind the
  /// sphere, the near half in front. The lower half of the ellipse is the near one.
  void _orbit(Canvas canvas, _Orbit o, double t, double s) {
    final a = s * o.reach;
    final b = a * o.tilt;
    final oval = Rect.fromCenter(center: Offset.zero, width: a * 2, height: b * 2);
    canvas.save();
    canvas.translate(scene.center.dx, scene.center.dy);
    canvas.rotate(o.roll);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = front ? 1.5 : 1
      ..color = o.line.withValues(alpha: front ? 0.44 : 0.26);
    // Angles run clockwise from the right, with y down: 0 to pi is the lower, nearer half.
    canvas.drawArc(oval, front ? 0 : math.pi, math.pi, false, line);

    final theta = 2 * math.pi * (t * o.turns + o.phase);
    final near = math.sin(theta); // -1 at the back, 1 at the front
    if ((near > 0) == front) {
      final at = Offset(a * math.cos(theta), b * math.sin(theta));
      // Nearer is bigger and brighter.
      final depth = (near + 1) / 2;
      final radius = s * o.lightSize * (0.72 + 0.42 * depth);
      canvas.drawCircle(
        at,
        radius * 2.4,
        Paint()
          ..color = o.light.withValues(alpha: 0.30 + 0.30 * depth)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 1.3),
      );
      canvas.drawCircle(at, radius, Paint()..color = o.light.withValues(alpha: 0.82 + 0.18 * depth));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => old.scene.size != scene.size || old.front != front;
}
