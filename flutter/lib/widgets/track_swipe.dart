import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import '../controller.dart';

/// Only enters the horizontal gesture arena. Scrolling and seeking stay with
/// the inner scroll view and sliders.
class TrackSwipe extends StatefulWidget {
  const TrackSwipe({
    required this.controller,
    required this.child,
    this.moveChild = true,
    this.onMotion,
    super.key,
  });
  final MusicController controller;
  final Widget child;
  final bool moveChild;
  final ValueChanged<bool>? onMotion;
  static const settleDuration = Duration(milliseconds: 125);

  @override
  State<TrackSwipe> createState() => _TrackSwipeState();
}

class _TrackSwipeState extends State<TrackSwipe>
    with SingleTickerProviderStateMixin {
  Offset origin = Offset.zero;
  double distance = 0;
  double initialShift = 0;
  bool dragging = false;
  bool moving = false;
  int revision = 0;

  void release() {
    dragging = false;
    final id = ++revision;
    reset();
    if (!moving) return;
    void settled() {
      if (!mounted || id != revision || dragging) return;
      moving = false;
      widget.onMotion?.call(false);
    }

    if (!shift.isAnimating) {
      settled();
    } else {
      void listen(AnimationStatus status) {
        if (status.isAnimating && id == revision) return;
        shift.removeStatusListener(listen);
        settled();
      }

      shift.addStatusListener(listen);
    }
  }

  bool diagonal = false;
  late final shift = AnimationController.unbounded(vsync: this);

  @override
  void dispose() {
    if (moving) {
      final callback = widget.onMotion;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => callback?.call(false),
      );
    }
    shift.dispose();
    super.dispose();
  }

  void reset() {
    if (shift.value == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      shift.value = 0;
      return;
    }
    shift.animateTo(
      0,
      duration: TrackSwipe.settleDuration,
      curve: Curves.easeOutCubic,
    );
  }

  String? startId;

  Future<void> finish(DragEndDetails details) async {
    release();
    if (diagonal) return;
    final speed = details.primaryVelocity ?? 0;
    final c = widget.controller;
    if (startId == null || startId != c.current?.id) return;
    if (distance.abs() < 56 && (speed.abs() < 450 || distance.abs() < 10))
      return;
    if (speed.abs() > 350 && speed.sign != distance.sign) return;
    try {
      if (distance < 0) {
        await c.next(fromSwipe: true);
      } else {
        await c.previous();
      }
    } catch (error) {
      if (mounted) c.report(error);
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    excludeFromSemantics: true,
    dragStartBehavior: DragStartBehavior.down,
    onHorizontalDragStart: (event) {
      revision++;
      dragging = true;
      if (!moving && widget.onMotion != null) {
        moving = true;
        widget.onMotion!(true);
      }
      origin = event.globalPosition;
      diagonal = false;
      shift.stop();
      initialShift = widget.moveChild ? shift.value : 0;
      distance = 0;
      startId = widget.controller.current?.id;
    },
    onHorizontalDragUpdate: (event) {
      final delta = event.globalPosition - origin;
      distance = delta.dx;
      if (delta.dy.abs() > 12 && delta.dy.abs() * 2 > distance.abs()) {
        diagonal = true;
      }
      if (MediaQuery.disableAnimationsOf(context)) return;
      if (!widget.moveChild) {
        shift.value = diagonal ? 0 : (distance * .55).clamp(-92.0, 92.0);
      } else if (diagonal) {
        if (!shift.isAnimating) reset();
      } else {
        // Follow the finger, with continuous resistance at the edge.
        shift.value = (initialShift + distance) / (1 + distance.abs() / 120);
      }
    },
    onHorizontalDragCancel: release,
    onHorizontalDragEnd: finish,
    child: widget.moveChild
        ? RepaintBoundary(
            child: ClipRect(child: SwipeMotion(child: widget.child)),
          )
        : widget.child,
  );
}

/// Only translate the cover in the expanded player. Keep scrolling, text,
/// transport controls and the position streams outside the moving layer.
class SwipeMotion extends StatelessWidget {
  const SwipeMotion({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shift = context.findAncestorStateOfType<_TrackSwipeState>()!.shift;
    if (context.findAncestorWidgetOfExactType<TrackSwipe>()!.moveChild) {
      return _SlideLayer(shift, child: RepaintBoundary(child: child));
    }
    return AnimatedBuilder(
      animation: shift,
      builder: (_, child) =>
          Transform.translate(offset: Offset(shift.value, 0), child: child),
      child: RepaintBoundary(child: child),
    );
  }
}

// Paint-only translation. A drag must not rebuild the bar or its siblings.
class _SlideLayer extends SingleChildRenderObjectWidget {
  const _SlideLayer(this.shift, {required super.child});
  final Animation<double> shift;
  @override
  _SlideRender createRenderObject(BuildContext context) => _SlideRender(shift);
  @override
  void updateRenderObject(BuildContext context, _SlideRender renderObject) {
    renderObject.animation = shift;
  }
}

class _SlideRender extends RenderTransform {
  _SlideRender(this._shift) : super(transform: Matrix4.identity());
  Animation<double> _shift;
  int? _pendingFrame;
  void _move() {
    // A touch panel can deliver multiple moves per display refresh. During
    // animation ticks we are already inside the frame and can update directly.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      _pendingFrame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
        _pendingFrame = null;
        _applyShift();
      });
    } else {
      _applyShift();
    }
  }

  void _applyShift() =>
      transform = Matrix4.translationValues(_shift.value, 0, 0);
  set animation(Animation<double> value) {
    if (identical(value, _shift)) return;
    if (attached) _shift.removeListener(_move);
    _shift = value;
    if (attached) _shift.addListener(_move);
    _move();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _shift.addListener(_move);
    _move();
  }

  @override
  void detach() {
    _shift.removeListener(_move);
    if (_pendingFrame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_pendingFrame!);
      _pendingFrame = null;
    }
    super.detach();
  }
}

/// Preview while dragging. Commit only after the pointer direction is known.
class SeekSlider extends StatefulWidget {
  const SeekSlider({
    required this.value,
    required this.max,
    required this.onChanged,
    this.secondaryTrackValue,
    this.semanticFormatterCallback,
    this.label,
    super.key,
  });
  final double value, max;
  final double? secondaryTrackValue;
  final ValueChanged<double>? onChanged;
  final String Function(double)? semanticFormatterCallback;
  final String? label;
  @override
  State<SeekSlider> createState() => _SeekSliderState();
}

class _SeekSliderState extends State<SeekSlider> {
  Offset? origin;
  double? preview;
  bool cancelled = false;
  void finish(bool commit) {
    final target = preview;
    origin = null;
    setState(() => preview = null);
    if (commit && !cancelled && target != null)
      widget.onChanged?.call(target.clamp(0, widget.max));
  }

  @override
  Widget build(BuildContext context) {
    final value = (preview ?? widget.value).clamp(0.0, widget.max);
    return Listener(
      onPointerDown: (e) {
        origin = e.position;
        cancelled = false;
      },
      onPointerMove: (e) {
        if (origin == null) return;
        final d = e.position - origin!;
        if (d.dy.abs() > 12 && d.dy.abs() * 2 > d.dx.abs()) {
          cancelled = true;
          setState(() => preview = null);
        }
      },
      onPointerCancel: (_) => finish(false),
      onPointerUp: (_) => finish(true),
      child: Slider(
        value: value,
        max: widget.max,
        secondaryTrackValue: widget.secondaryTrackValue?.clamp(
          value,
          widget.max,
        ),
        label: widget.label == null
            ? null
            : widget.semanticFormatterCallback?.call(value) ?? widget.label,
        semanticFormatterCallback: widget.semanticFormatterCallback,
        onChanged: widget.onChanged == null
            ? null
            : (v) {
                if (origin == null) {
                  widget.onChanged!(v);
                  return;
                }
                if (!cancelled) setState(() => preview = v);
              },
      ),
    );
  }
}
