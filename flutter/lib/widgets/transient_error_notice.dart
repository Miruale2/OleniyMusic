import 'dart:async';
import 'package:flutter/material.dart';
import '../controller.dart';

/// One non-interactive top notice; never covers/blocks bottom player controls
/// and never queues network errors behind previous messages.
class TransientErrorNotice extends StatefulWidget {
  const TransientErrorNotice({
    required this.controller,
    required this.child,
    super.key,
  });
  final MusicController controller;
  final Widget child;
  @override
  State<TransientErrorNotice> createState() => _TransientErrorNoticeState();
}

class _TransientErrorNoticeState extends State<TransientErrorNotice> {
  Timer? _timer;
  String? _message;
  String? _lastMessage;
  DateTime? _lastShown;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  void _changed() {
    final message = widget.controller.error;
    if (message == null || !mounted) return;
    widget.controller.clearError();
    final now = DateTime.now();
    if (message == _lastMessage &&
        _lastShown != null &&
        now.difference(_lastShown!) < const Duration(seconds: 3)) {
      return;
    }
    _lastMessage = message;
    _lastShown = now;
    _timer?.cancel();
    setState(() => _message = message);
    _timer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _message = null);
    });
  }

  @override
  void didUpdateWidget(covariant TransientErrorNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(child: widget.child),
      if (_message != null)
        Positioned(
          top: 8,
          left: 16,
          right: 16,
          child: IgnorePointer(
            child: SafeArea(
              bottom: false,
              child: Material(
                key: const ValueKey('transient-error-notice'),
                elevation: 4,
                borderRadius: BorderRadius.circular(12),
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _message!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}
