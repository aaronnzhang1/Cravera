import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_colors.dart';

/// Lets the guest decide on a pick by swiping: right is "Let's go", left is
/// "Not this" (TASK-UI-5). The card follows the finger and tilts a little;
/// a label shows which way it will go. Let go past the threshold (or flick)
/// to decide; otherwise it springs back. The buttons stay for anyone who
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

  /// A flick faster than this (logical pixels a second) decides too.
  static const flickSpeed = 900.0;

  @override
  State<SwipeDecision> createState() => _SwipeDecisionState();
}

class _SwipeDecisionState extends State<SwipeDecision> with SingleTickerProviderStateMixin {
  late final AnimationController _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  double _dx = 0;
  double _width = 1;
  Animation<double>? _return;

  /// Whether the drag is past the threshold, so the haptic tick fires once
  /// when it crosses, not on every frame.
  bool _armed = false;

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
    _back.stop();
    _return = null;
  }

  void _onUpdate(DragUpdateDetails d) {
    setState(() => _dx += d.delta.dx);
    final armed = _dx.abs() > _width * SwipeDecision.threshold;
    if (armed != _armed) {
      _armed = armed;
      if (armed) HapticFeedback.selectionClick();
    }
  }

  void _onEnd(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final far = _dx.abs() > _width * SwipeDecision.threshold;
    // A flick only counts in the direction the card is already going.
    final flick = v.abs() > SwipeDecision.flickSpeed && v.sign == _dx.sign;
    final right = _dx > 0;
    _armed = false;
    if (_dx != 0 && (far || flick)) {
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
    _return = Tween(begin: _dx, end: 0.0).animate(CurvedAnimation(parent: _back, curve: Curves.easeOutBack));
    _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _width = box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 1;
        final progress = (_dx.abs() / (_width * SwipeDecision.threshold)).clamp(0.0, 1.0);
        final right = _dx > 0;
        return GestureDetector(
          onHorizontalDragStart: _onStart,
          onHorizontalDragUpdate: _onUpdate,
          onHorizontalDragEnd: _onEnd,
          onHorizontalDragCancel: () => _springBack(animate: true),
          child: Stack(
            children: [
              Transform.translate(
                offset: Offset(_dx, 0),
                child: Transform.rotate(angle: _dx / _width * 0.08, child: widget.child),
              ),
              if (_dx != 0)
                Positioned(
                  top: 24,
                  left: right ? 24 : null,
                  right: right ? null : 24,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: progress,
                      child: _DecisionLabel(text: right ? widget.rightLabel : widget.leftLabel, positive: right),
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

class _DecisionLabel extends StatelessWidget {
  final String text;
  final bool positive;
  const _DecisionLabel({required this.text, required this.positive});

  @override
  Widget build(BuildContext context) {
    final color = positive ? AppColors.accent : AppColors.textPrimary;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: color, width: 2),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: color)),
      ),
    );
  }
}
