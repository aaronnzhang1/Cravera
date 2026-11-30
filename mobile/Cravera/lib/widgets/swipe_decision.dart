import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_colors.dart';

/// Lets the guest decide on a pick by swiping: right is "Let's go", left is
/// "Not this" (TASK-UI-5). The card follows the finger and tilts a little.
/// A wash of colour on the card and a large badge over it (olive arrow for
/// "Let's go", tomato cross for "Not this") show which way it is going, and
/// the badge fills in once letting go will decide. The badge stays in the
/// middle of the view, not on the moving card, so it is whole on any screen
/// and at any text size. Let go past the threshold to decide; otherwise it
/// springs back. Distance alone decides (no flick rule), so the badge is
/// always right about what letting go will do. The buttons stay for anyone who
/// can't or won't swipe, so this only adds a second way in.
///
/// Horizontal swipes inside [child] that something else claims first (the
/// photo gallery) stay with it, so photos still page.
class SwipeDecision extends StatefulWidget {
  final Widget child;
  final VoidCallback onLeft;
  final VoidCallback onRight;
  final String leftLabel;
  final String rightLabel;

  const SwipeDecision({
    super.key,
    required this.child,
    required this.onLeft,
    required this.onRight,
    this.leftLabel = 'Not this',
    this.rightLabel = "Let's go",
  });

  /// Share of the width the card must travel to count as a decision.
  static const threshold = 0.28;

  /// The furthest the card is drawn from the middle, as a share of the width,
  /// however far the finger goes: far enough to decide, never so far that the
  /// badge on the card leaves the screen while the finger is still down. Only
  /// the drawing is capped: the decision follows the finger.
  static const maxTravel = 0.5;

  @override
  State<SwipeDecision> createState() => _SwipeDecisionState();
}

class _SwipeDecisionState extends State<SwipeDecision> with SingleTickerProviderStateMixin {
  late final AnimationController _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  /// How far the finger has dragged (or, while springing back, where the card is).
  double _dx = 0;
  double _width = 1;

  /// Where the card is drawn: [_dx], capped at [SwipeDecision.maxTravel].
  double get _shownDx {
    final limit = _width * SwipeDecision.maxTravel;
    return _dx.clamp(-limit, limit);
  }

  /// Far enough that letting go decides. One rule for the badge filling in,
  /// the haptic tick and the release, so they can never disagree.
  bool get _past => _dx.abs() >= _width * SwipeDecision.threshold;
  Animation<double>? _return;

  /// Whether the drag is past the threshold, so the haptic tick fires once
  /// when it crosses, not on every frame.
  bool _armed = false;

  /// True only while a finger is dragging the card. The direction feedback
  /// shows only then: a card springing back overshoots the middle for a
  /// moment, and must not flash the opposite decision on its way.
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _back.addListener(() {
      if (_return != null) setState(() => _dx = _return!.value);
    });
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  void _onStart(DragStartDetails _) {
    // Every swipe is judged on its own travel: a card caught on its way back
    // starts again from the middle, so two short drags never add up to a decision.
    _back.stop();
    _return = null;
    _armed = false;
    setState(() {
      _dx = 0;
      _dragging = true;
    });
  }

  void _onUpdate(DragUpdateDetails d) {
    setState(() => _dx += d.delta.dx);
    final armed = _past;
    if (armed != _armed) {
      _armed = armed;
      if (armed) HapticFeedback.selectionClick();
    }
  }

  void _onEnd(DragEndDetails d) {
    // The same rule the badge showed: far enough, or not.
    final far = _past;
    final right = _dx > 0;
    _armed = false;
    _dragging = false;
    if (far) {
      HapticFeedback.mediumImpact();
      // The card comes back to rest either way: after "Not this" the next
      // place takes its spot, after "Let's go" the directions sheet opens over it.
      _springBack(animate: false);
      right ? widget.onRight() : widget.onLeft();
    } else {
      _springBack(animate: true);
    }
  }

  void _springBack({required bool animate}) {
    if (!animate || MediaQuery.of(context).disableAnimations) {
      _back.stop();
      _return = null;
      setState(() => _dx = 0);
      return;
    }
    // From where the card is drawn, not from where the finger got to.
    _dx = _shownDx;
    _return = Tween(begin: _dx, end: 0.0).animate(CurvedAnimation(parent: _back, curve: Curves.easeOutBack));
    _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _width = box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 1;
        final progress = _past ? 1.0 : (_dx.abs() / (_width * SwipeDecision.threshold)).clamp(0.0, 1.0);
        final right = _dx > 0;
        final shown = _shownDx;
        return GestureDetector(
          onHorizontalDragStart: _onStart,
          onHorizontalDragUpdate: _onUpdate,
          onHorizontalDragEnd: _onEnd,
          onHorizontalDragCancel: () {
            _dragging = false;
            _springBack(animate: true);
          },
          child: Stack(
            children: [
              Transform.translate(
                offset: Offset(shown, 0),
                child: Transform.rotate(
                  angle: shown / _width * 0.08,
                  // The wash rides on the card.
                  child: Stack(
                    children: [
                      widget.child,
                      if (_dragging && _dx != 0)
                        Positioned.fill(child: IgnorePointer(child: _SwipeWash(positive: right, progress: progress))),
                    ],
                  ),
                ),
              ),
              // The badge does not: it stays where it can always be read.
              if (_dragging && _dx != 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: _SwipeBadge(
                      label: right ? widget.rightLabel : widget.leftLabel,
                      positive: right,
                      progress: progress,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

Color _decisionColor(bool positive) => positive ? AppColors.accent : AppColors.tomato;

/// A wash of the decision's colour over the card, strongest on the side that
/// stays on screen longest. [progress] runs from 0 to 1 at the threshold.
class _SwipeWash extends StatelessWidget {
  final bool positive;
  final double progress;
  const _SwipeWash({required this.positive, required this.progress});

  @override
  Widget build(BuildContext context) {
    final color = _decisionColor(positive);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: positive ? Alignment.centerLeft : Alignment.centerRight,
          end: positive ? Alignment.centerRight : Alignment.centerLeft,
          colors: [color.withValues(alpha: 0.36 * progress), color.withValues(alpha: 0.08 * progress)],
        ),
      ),
    );
  }
}

/// The badge for a swipe in progress, in the middle of the view. At
/// [progress] 1 it fills in and reaches its full size, so it is plain that
/// letting go will decide. Its text grows with the system setting only up to
/// 1.5x, and the whole badge shrinks to fit a narrow or short view. It is
/// laid out at its full size and only ever drawn smaller, so it is never cut.
class _SwipeBadge extends StatelessWidget {
  final String label;
  final bool positive;
  final double progress;
  const _SwipeBadge({required this.label, required this.positive, required this.progress});

  @override
  Widget build(BuildContext context) {
    final armed = progress >= 1;
    final still = MediaQuery.disableAnimationsOf(context);
    return Align(
      alignment: const Alignment(0, -0.45),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: AnimatedScale(
            // Never above 1: the box it was fitted in is its largest size.
            scale: armed ? 1 : 0.64 + 0.25 * progress,
            duration: still ? Duration.zero : const Duration(milliseconds: 120),
            curve: Curves.easeOutBack,
            // Always opaque, so the label keeps its contrast from the first
            // moment; size and the outline-to-fill change show progress.
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.5,
              child: _DecisionBadge(text: label, positive: positive, armed: armed, color: _decisionColor(positive)),
            ),
          ),
        ),
      ),
    );
  }
}

/// A round icon over the decision's name. Outlined on white while the card
/// can still spring back; filled once letting go decides.
class _DecisionBadge extends StatelessWidget {
  final String text;
  final bool positive;
  final bool armed;
  final Color color;
  const _DecisionBadge({required this.text, required this.positive, required this.armed, required this.color});

  @override
  Widget build(BuildContext context) {
    final fill = armed ? color : AppColors.surface;
    final ink = armed ? AppColors.onAccent : color;
    return Column(
      key: Key(armed ? 'swipe-badge-armed' : 'swipe-badge'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 84,
          height: 84,
          decoration: BoxDecoration(
            color: fill,
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 3),
            boxShadow: armed ? [BoxShadow(color: color.withValues(alpha: 0.45), blurRadius: 22)] : null,
          ),
          child: Icon(positive ? Icons.navigation_rounded : Icons.close_rounded, size: 42, color: ink),
        ),
        const SizedBox(height: 8),
        DecoratedBox(
          decoration: BoxDecoration(
            color: fill,
            border: Border.all(color: color, width: 2),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Text(
              text,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(color: ink, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }
}
