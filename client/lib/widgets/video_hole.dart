import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../window.dart';

/// Where an HDR picture goes. Flutter can't draw HDR, so mpv draws it in a
/// window right under the app's (see AppWindow.openVideo). This leaves the
/// place empty, so that it shows, and tells that window where it is.
class VideoHole extends LeafRenderObjectWidget {
  const VideoHole({super.key});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderVideoHole(View.of(context).devicePixelRatio);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderVideoHole).ratio = View.of(context).devicePixelRatio;
}

class _RenderVideoHole extends RenderBox {
  _RenderVideoHole(this._ratio);

  double _ratio;
  set ratio(double v) {
    if (v == _ratio) return;
    _ratio = v;
    markNeedsPaint();
  }

  Rect? _told;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    context.canvas.drawRect(offset & size, Paint()..blendMode = BlendMode.clear);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!attached || !hasSize) return;
      // (The view's own ratio: the app may be drawn larger or smaller, see
      // ui_scale.dart.)
      final l = MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size);
      final r = Rect.fromLTRB(l.left * _ratio, l.top * _ratio, l.right * _ratio, l.bottom * _ratio);
      if (r == _told) return;
      _told = r;
      final (x, y) = (r.left.round(), r.top.round());
      AppWindow.placeVideo(x, y, r.right.round() - x, r.bottom.round() - y);
    });
  }
}
