import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Shows the leading [factor] of [sliver]'s length, clipped: a list that
/// unfolds from under its heading and folds back into it.
///
/// A sliver, where `SizeTransition` and `AnimatedSize` are boxes: the list
/// under it stays lazy, so a group of two hundred exercises lays out only
/// what the reveal has reached. With [factor] at 1 it is the sliver itself.
///
/// For a list that grows down the screen, which is every list here.
class SliverReveal extends SingleChildRenderObjectWidget {
  final Animation<double> factor;

  const new({super.key, required this.factor, required Widget sliver}) : super(child: sliver);

  @override
  RenderSliverReveal createRenderObject(BuildContext context) => RenderSliverReveal(factor: factor);

  @override
  void updateRenderObject(BuildContext context, RenderSliverReveal renderObject) => renderObject.factor = factor;
}

class RenderSliverReveal extends RenderProxySliver {
  new({required this._factor});

  Animation<double> _factor;

  Animation<double> get factor => _factor;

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
    if (_whole) {
      geometry = whole;
      return;
    }
    // the part of the list the reveal has reached, less what of it has
    // scrolled off the top
    final extent = whole.scrollExtent * _factor.value.clamp(0.0, 1.0);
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

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    final shown = geometry?.paintExtent ?? 0;
    if (child == null || shown <= 0) return;
    if (_whole) return context.paintChild(child, offset);
    // what the list laid out past the reveal is there, and not yet seen
    context.pushClipRect(
      needsCompositing,
      offset,
      Rect.fromLTWH(0, 0, constraints.crossAxisExtent, shown),
      (context, offset) => context.paintChild(child, offset),
    );
  }
}
