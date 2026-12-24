import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

/// Whether the system font is large enough (1.3x or more) to switch
/// layouts that can't measure themselves, such as the ledger row's date
/// column. Rows built on [FitOrStack] decide by measuring instead.
bool isLargeText(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(10) >= 13;

/// A name on the left and a value (an amount, a percentage) on the right.
/// When the value would leave the name too little room, as with a large
/// system font on a phone, it moves under the name instead of clipping.
class LabelValueRow extends StatelessWidget {
  /// An icon or avatar before the name; stays beside it in both layouts.
  final Widget? leading;
  final Widget label;
  final Widget value;

  /// After the value (a chevron, a menu); stays on the first line.
  final Widget? trailing;
  final double leadingGap;

  const LabelValueRow({
    super.key,
    this.leading,
    required this.label,
    required this.value,
    this.trailing,
    this.leadingGap = 8,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (leading != null) ...[leading!, SizedBox(width: leadingGap)],
        Expanded(
          child: FitOrStack(start: label, end: value),
        ),
        ?trailing,
      ],
    );
  }
}

/// [start] and [end] side by side when [end] fits in what is left after
/// giving [start] at least [minStartFraction] of the width; otherwise
/// [end] goes on its own line under [start]. [start] takes the remaining
/// width in the side-by-side layout, like an [Expanded] in a [Row].
class FitOrStack extends MultiChildRenderObjectWidget {
  final double gap;
  final double minStartFraction;

  FitOrStack({
    super.key,
    required Widget start,
    required Widget end,
    this.gap = 12,
    this.minStartFraction = 0.4,
  }) : super(children: [start, end]);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFitOrStack(gap: gap, minStartFraction: minStartFraction);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderFitOrStack)
      ..gap = gap
      ..minStartFraction = minStartFraction;
  }
}

class _FitOrStackParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFitOrStack extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FitOrStackParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FitOrStackParentData> {
  _RenderFitOrStack({required double gap, required double minStartFraction})
    : _gap = gap,
      _minStartFraction = minStartFraction;

  double _gap;
  set gap(double v) {
    if (v == _gap) return;
    _gap = v;
    markNeedsLayout();
  }

  double _minStartFraction;
  set minStartFraction(double v) {
    if (v == _minStartFraction) return;
    _minStartFraction = v;
    markNeedsLayout();
  }

  /// Space between the lines when stacked.
  static const double _lineGap = 2;

  RenderBox get _start => firstChild!;
  RenderBox get _end => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FitOrStackParentData) {
      child.parentData = _FitOrStackParentData();
    }
  }

  bool _sideBySide(double maxWidth) {
    if (!maxWidth.isFinite) return true;
    final endWidth = _end.getMaxIntrinsicWidth(double.infinity);
    return endWidth + _gap <= maxWidth * (1 - _minStartFraction);
  }

  ({Size size, Offset start, Offset end}) _arrange(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints c) layoutChild,
  ) {
    final maxWidth = constraints.maxWidth;
    if (_sideBySide(maxWidth)) {
      final endSize = layoutChild(
        _end,
        BoxConstraints(
          maxWidth: maxWidth.isFinite ? maxWidth : double.infinity,
        ),
      );
      final startWidth = maxWidth.isFinite
          ? math.max(0.0, maxWidth - endSize.width - _gap)
          : _start.getMaxIntrinsicWidth(double.infinity);
      final startSize = layoutChild(
        _start,
        BoxConstraints.tightFor(width: startWidth),
      );
      final height = math.max(startSize.height, endSize.height);
      final width = maxWidth.isFinite
          ? maxWidth
          : startSize.width + _gap + endSize.width;
      return (
        size: constraints.constrain(Size(width, height)),
        start: Offset(0, (height - startSize.height) / 2),
        end: Offset(width - endSize.width, (height - endSize.height) / 2),
      );
    }
    final startSize = layoutChild(
      _start,
      BoxConstraints.tightFor(width: maxWidth),
    );
    final endSize = layoutChild(_end, BoxConstraints(maxWidth: maxWidth));
    return (
      size: constraints.constrain(
        Size(maxWidth, startSize.height + _lineGap + endSize.height),
      ),
      start: Offset.zero,
      end: Offset(0, startSize.height + _lineGap),
    );
  }

  @override
  void performLayout() {
    final r = _arrange(constraints, (child, c) {
      child.layout(c, parentUsesSize: true);
      return child.size;
    });
    size = r.size;
    (_start.parentData! as _FitOrStackParentData).offset = r.start;
    (_end.parentData! as _FitOrStackParentData).offset = r.end;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _arrange(constraints, (child, c) => child.getDryLayout(c)).size;

  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    _start.getMinIntrinsicWidth(height),
    _end.getMinIntrinsicWidth(height),
  );

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _start.getMaxIntrinsicWidth(height) +
      _gap +
      _end.getMaxIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
