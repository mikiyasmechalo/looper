import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Listens for both mouse-wheel scroll (`PointerScrollEvent`) and precision
/// trackpad two-finger scroll (`PointerPanZoomUpdateEvent`) to adjust volume.
class VolumeScrollListener extends StatefulWidget {
  final Widget child;
  final ValueChanged<double> onVolumeDelta;
  final bool Function()? shouldIgnore;
  final HitTestBehavior behavior;

  const VolumeScrollListener({
    super.key,
    required this.child,
    required this.onVolumeDelta,
    this.shouldIgnore,
    this.behavior = HitTestBehavior.deferToChild,
  });

  @override
  State<VolumeScrollListener> createState() => _VolumeScrollListenerState();
}

class _VolumeScrollListenerState extends State<VolumeScrollListener> {
  static const double _panThresholdPx = 14.0;
  static const double _panVolumeStep = 0.025;
  double _panAccumulator = 0.0;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: widget.behavior,
      onPointerSignal: (event) {
        if (widget.shouldIgnore?.call() == true) return;
        if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
          final delta = event.scrollDelta.dy < 0 ? 0.05 : -0.05;
          widget.onVolumeDelta(delta);
        }
      },
      onPointerPanZoomStart: (_) {
        _panAccumulator = 0.0;
      },
      onPointerPanZoomUpdate: (event) {
        if (widget.shouldIgnore?.call() == true) return;
        final dy = event.panDelta.dy;
        if (dy == 0) return;
        _panAccumulator += dy;
        while (_panAccumulator.abs() >= _panThresholdPx) {
          final sign = _panAccumulator > 0 ? 1.0 : -1.0;
          widget.onVolumeDelta(sign * _panVolumeStep);
          _panAccumulator -= sign * _panThresholdPx;
        }
      },
      onPointerPanZoomEnd: (_) {
        _panAccumulator = 0.0;
      },
      child: widget.child,
    );
  }
}
