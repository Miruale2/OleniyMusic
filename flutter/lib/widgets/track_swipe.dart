import 'package:flutter/material.dart';
import '../controller.dart';

/// Only enters the horizontal gesture arena. Scrolling and seeking stay with
/// the inner scroll view and sliders.
class TrackSwipe extends StatefulWidget {
  const TrackSwipe({required this.controller, required this.child, super.key});
  final MusicController controller;
  final Widget child;

  @override
  State<TrackSwipe> createState() => _TrackSwipeState();
}

class _TrackSwipeState extends State<TrackSwipe> {
  double distance = 0;
  String? startId;

  Future<void> finish(DragEndDetails details) async {
    final speed = details.primaryVelocity ?? 0;
    final c = widget.controller;
    if (startId == null || startId != c.current?.id) return;
    if (distance.abs() < 56 && (speed.abs() < 450 || distance.abs() < 10))
      return;
    if (speed.abs() > 350 && speed.sign != distance.sign) return;
    try {
      if (distance < 0) {
        await c.next();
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
    onHorizontalDragStart: (_) {
      distance = 0;
      startId = widget.controller.current?.id;
    },
    onHorizontalDragUpdate: (event) => distance += event.delta.dx,
    onHorizontalDragEnd: finish,
    child: widget.child,
  );
}
