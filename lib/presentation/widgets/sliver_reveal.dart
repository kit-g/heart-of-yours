import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Shows the leading [factor] of what can be seen of [sliver], clipped: a
/// list that unfolds from under its heading and folds back into it.
///
/// A sliver, where `SizeTransition` and `AnimatedSize` are boxes, so the list
/// under it stays as lazy as any sliver: it builds a screen of rows and its
/// cache, never the whole of a long group. The reveal runs over the part of
/// the list the screen has room for, not over its whole length: a group of
/// two hundred exercises is past the bottom of the screen after a frame
/// either way, and would otherwise show no unfolding at all. With [factor]
/// at 1 it is the sliver itself.
///
/// For a list that grows down the screen, which is every list here.
class SliverReveal extends SingleChildRenderObjectWidget {
  final Animation<double> factor;

  const new({super.key, required this.factor, required Widget sliver}) : super(child: sliver);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSliverReveal(factor);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderSliverReveal).factor = factor;
  }
}

class _RenderSliverReveal extends RenderProxySliver {
  new(this._factor);

  Animation<double> _factor;

  set factor(Animation<double> value) {
    if (identical(value, _factor)) return;
    if (attached) _factor.removeListener(markNeedsLayout);
    _factor = value;
    if (attached) _factor.addListener(markNeedsLayout);
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _factor.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _factor.removeListener(markNeedsLayout);
    super.detach();
  }

  bool get _whole => _factor.value >= 1;

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      geometry = .zero;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    final whole = child.geometry!;
    // a correction the list asks for is the viewport's to make before
    // anything else is true of it: handed on as it is
    if (_whole || whole.scrollOffsetCorrection != null) {
      geometry = whole;
      return;
    }
    // what of the list there is room to see, from its start: the reveal
    // runs over that, less what of it has scrolled off the top
    final room = math.min(whole.scrollExtent, constraints.scrollOffset + constraints.remainingPaintExtent);
    final extent = room * _factor.value.clamp(0.0, 1.0);
    final reached = math.max(0.0, extent - constraints.scrollOffset);
    final shown = math.min(whole.paintExtent, math.min(reached, constraints.remainingPaintExtent));
    geometry = SliverGeometry(
      scrollExtent: extent,
      paintExtent: shown,
      layoutExtent: math.min(whole.layoutExtent, shown),
      maxPaintExtent: math.max(shown, math.min(whole.maxPaintExtent, extent)),
      hitTestExtent: shown,
      hasVisualOverflow: true,
    );
  }

  /// The part of the list that shows, in its own coordinates; null when all
  /// of it does.
  Rect? get _clip {
    if (_whole) return null;
    return .fromLTWH(0, 0, constraints.crossAxisExtent, geometry?.paintExtent ?? 0);
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) => _clip ?? super.describeApproximatePaintClip(child);

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || (geometry?.paintExtent ?? 0) <= 0) {
      layer = null;
      return;
    }
    switch (_clip) {
      case null:
        layer = null;
        context.paintChild(child, offset);
      // what the list laid out past the reveal is there, and not yet seen
      case final Rect clip:
        layer = context.pushClipRect(
          needsCompositing,
          offset,
          clip,
          (context, offset) => context.paintChild(child, offset),
          oldLayer: layer as ClipRectLayer?,
        );
    }
  }
}
