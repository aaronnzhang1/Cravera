import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../core/app_colors.dart';

/// Cravera's "presence": a glass sphere lit from the top left, with colour
/// slowly turning inside it and a glow that breathes. It stands for the AI
/// concierge, and doubles as the logo.
///
/// Built from layers inside one clipped circle (Home v2, 2026-11-30): a base
/// gradient, two colour swirls turning against each other, shading on the
/// lower right, a soft light bounced from below, a highlight and a glint.
///
/// [thinking] makes it swirl faster, for while a search runs.
class CraveraLogo extends StatefulWidget {
  final double size;
  final bool thinking;

  const CraveraLogo({super.key, this.size = 104, this.thinking = false});

  /// Below this size (the chat header) the counter-swirl and the glint are
  /// left out: they can't be seen, and the orb stays cheap to draw.
  static const richFrom = 48.0;

  @override
  State<CraveraLogo> createState() => _CraveraLogoState();
}

class _CraveraLogoState extends State<CraveraLogo> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);

  Duration get _period => widget.thinking ? const Duration(milliseconds: 1600) : const Duration(seconds: 6);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(CraveraLogo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.thinking != widget.thinking) _sync();
  }

  void _sync() {
    _controller.duration = _period;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // The sphere's own colours: the palette's greens, a paler one where the
  // light lands and a deeper one in the shade.
  static const _lit = Color(0xFFF1F7E4);
  static const _pale = Color(0xFFC4D6A3);
  static const _deep = Color(0xFF557235);
  static const _shade = Color(0xFF2F4319);

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final rich = size >= CraveraLogo.richFrom;
    return ExcludeSemantics(
      // Its own layer: the orb repaints every frame, what is around it doesn't.
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final angle = _controller.value * 2 * math.pi;
            final breath = (math.sin(angle) + 1) / 2;
            // Align keeps the orb round when a parent (such as a ListView)
            // forces its children to full width.
            return Align(
              widthFactor: 1,
              heightFactor: 1,
              child: SizedBox.square(
                dimension: size,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [
                      // The glow, breathing.
                      BoxShadow(
                        color: AppColors.accentLight.withValues(alpha: 0.32 + 0.20 * breath),
                        blurRadius: size * (0.34 + 0.14 * breath),
                      ),
                      // Its weight: a shadow below, as under a solid thing.
                      BoxShadow(
                        color: _shade.withValues(alpha: 0.34),
                        blurRadius: size * 0.26,
                        offset: Offset(0, size * 0.13),
                      ),
                    ],
                  ),
                  child: ClipOval(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // The sphere itself, lit from the top left.
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: Alignment(-0.32, -0.48),
                              radius: 1.05,
                              colors: [_lit, _pale, AppColors.accentLight, _deep, _shade],
                              stops: [0.0, 0.18, 0.44, 0.72, 1.0],
                            ),
                          ),
                        ),
                        // Colour turning inside it. One blur for both swirls,
                        // so the colours melt instead of meeting at a point.
                        ImageFiltered(
                          imageFilter: ImageFilter.blur(sigmaX: size * 0.11, sigmaY: size * 0.11),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Transform.rotate(
                                angle: angle,
                                child: const DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: SweepGradient(
                                      colors: [
                                        Color(0x00F4F8EC),
                                        Color(0xB3F4F8EC),
                                        Color(0x00F4F8EC),
                                        Color(0x66C98B6B),
                                        Color(0x00F4F8EC),
                                        Color(0xB3CFE0B0),
                                        Color(0x00F4F8EC),
                                      ],
                                      stops: [0.0, 0.14, 0.30, 0.47, 0.64, 0.81, 1.0],
                                    ),
                                  ),
                                ),
                              ),
                              if (rich)
                                Padding(
                                  padding: EdgeInsets.all(size * 0.08),
                                  child: Transform.rotate(
                                    // The other way, so the inside never looks like one disc turning.
                                    angle: -angle,
                                    child: const DecoratedBox(
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        gradient: SweepGradient(
                                          colors: [
                                            Color(0x002F4319),
                                            Color(0x802F4319),
                                            Color(0x002F4319),
                                            Color(0x73F4F8EC),
                                            Color(0x002F4319),
                                          ],
                                          stops: [0.0, 0.22, 0.44, 0.67, 1.0],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        // Shade on the lower right: what makes it a ball, not a disc.
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: Alignment(-0.3, -0.42),
                              radius: 1.08,
                              colors: [Color(0x00182409), Color(0x00182409), Color(0x8C182409)],
                              stops: [0.0, 0.56, 1.0],
                            ),
                          ),
                        ),
                        // Light bounced back up from the floor.
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: Alignment(0.08, 0.98),
                              radius: 0.42,
                              colors: [Color(0x8CE2F0CA), Color(0x00E2F0CA)],
                            ),
                          ),
                        ),
                        // The highlight, drifting a little so the surface reads as wet glass.
                        Align(
                          alignment: Alignment(-0.44 + 0.04 * math.cos(angle), -0.60 + 0.03 * math.sin(angle)),
                          child: Transform(
                            alignment: Alignment.center,
                            // Tilted and stretched: an oval of light, as on a curved surface.
                            transform: Matrix4.rotationZ(-0.42)..multiply(Matrix4.diagonal3Values(1.55, 1.0, 1.0)),
                            child: SizedBox.square(
                              dimension: size * 0.30,
                              child: const DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: RadialGradient(
                                    colors: [Color(0xEBFFFFFF), Color(0x59FFFFFF), Color(0x00FFFFFF)],
                                    stops: [0.0, 0.42, 1.0],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (rich)
                          Align(
                            alignment: const Alignment(0.34, -0.60),
                            child: SizedBox.square(
                              dimension: size * 0.09,
                              child: const DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: RadialGradient(colors: [Color(0xD9FFFFFF), Color(0x00FFFFFF)]),
                                ),
                              ),
                            ),
                          ),
                        // A thin bright rim, as glass has at its edge.
                        DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: const Color(0x73FFFFFF), width: size >= CraveraLogo.richFrom ? 1 : 0.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
