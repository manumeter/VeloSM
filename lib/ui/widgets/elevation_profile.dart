import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Elevation chart over distance. The part before the [marker] (the current
/// position) is grey.
class ElevationProfile extends StatelessWidget {
  /// (distance in m, elevation in m)
  final List<(double, double)> data;
  final double? marker;
  final List<double> dividers;
  final double height;

  /// Distance the kilometers on the axis count from.
  final double origin;

  const ElevationProfile({
    super.key,
    required this.data,
    this.marker,
    this.dividers = const [],
    this.height = 140,
    this.origin = 0,
  });

  @override
  Widget build(BuildContext context) {
    if (data.length < 2) {
      return SizedBox(
        height: height,
        child: const Center(child: Text('No elevation data for this section.')),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _ProfilePainter(
          data,
          marker,
          dividers,
          origin,
          fill: scheme.primary.withValues(alpha: 0.25),
          line: scheme.primary,
          text: Theme.of(context).textTheme.bodySmall!,
          past: scheme.outline,
          markerColor: scheme.error,
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _ProfilePainter extends CustomPainter {
  final List<(double, double)> data;
  final double? marker;
  final List<double> dividers;
  final double origin;
  final Color fill, line, past, markerColor;
  final TextStyle text;

  _ProfilePainter(this.data, this.marker, this.dividers, this.origin,
      {required this.fill,
      required this.line,
      required this.past,
      required this.text,
      required this.markerColor});

  @override
  void paint(Canvas canvas, Size size) {
    const left = 40.0, bottom = 18.0, top = 6.0;
    final w = size.width - left - 4;
    final h = size.height - bottom - top;
    final d0 = data.first.$1, d1 = data.last.$1;
    var eMin = data.map((e) => e.$2).reduce(math.min);
    var eMax = data.map((e) => e.$2).reduce(math.max);
    if (eMax - eMin < 50) {
      final mid = (eMax + eMin) / 2;
      eMin = mid - 25;
      eMax = mid + 25;
    }
    double x(double d) => left + (d - d0) / (d1 - d0) * w;
    double y(double e) => top + h - (e - eMin) / (eMax - eMin) * h;

    final path = Path()..moveTo(x(data.first.$1), y(data.first.$2));
    for (final p in data.skip(1)) {
      path.lineTo(x(p.$1), y(p.$2));
    }
    final area = Path.from(path)
      ..lineTo(x(d1), top + h)
      ..lineTo(x(d0), top + h)
      ..close();
    void draw(double from, double to, Color fill, Color line) {
      canvas
        ..save()
        ..clipRect(Rect.fromLTRB(from, 0, to, size.height))
        ..drawPath(area, Paint()..color = fill)
        ..drawPath(
            path,
            Paint()
              ..color = line
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2)
        ..restore();
    }

    final here = marker == null ? left : x(marker!.clamp(d0, d1));
    if (here > left) draw(0, here, past.withValues(alpha: 0.15), past);
    draw(here, size.width, fill, line);

    final grid = Paint()
      ..color = text.color!.withValues(alpha: 0.3)
      ..strokeWidth = 1;
    for (final d in dividers) {
      if (d <= d0 || d >= d1) continue;
      canvas.drawLine(Offset(x(d), top), Offset(x(d), top + h), grid);
    }
    void label(String s, Offset o, {bool right = false}) {
      final tp = TextPainter(text: TextSpan(text: s, style: text), textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, right ? o - Offset(tp.width, 0) : o);
    }

    label('${eMax.round()} m', Offset(left - 4, top - 2), right: true);
    label('${eMin.round()} m', Offset(left - 4, top + h - 12), right: true);
    String km(double d) => '${((d - origin) / 1000).round()} km';
    label(km(d0), Offset(left, top + h + 2));
    label(km(d1), Offset(size.width - 4, top + h + 2), right: true);

    if (marker != null && marker! >= d0 && marker! <= d1) {
      final mx = x(marker!);
      canvas.drawLine(
          Offset(mx, top),
          Offset(mx, top + h),
          Paint()
            ..color = markerColor
            ..strokeWidth = 2);
      var i = data.indexWhere((p) => p.$1 >= marker!);
      if (i < 0) i = data.length - 1;
      final (b, eb) = data[i];
      final (a, ea) = data[math.max(0, i - 1)];
      final e = b == a ? eb : ea + (eb - ea) * (marker! - a) / (b - a);
      canvas
        ..drawCircle(Offset(mx, y(e)), 6, Paint()..color = Colors.white)
        ..drawCircle(Offset(mx, y(e)), 4.5, Paint()..color = markerColor);
    }
  }

  @override
  bool shouldRepaint(_ProfilePainter old) =>
      old.data != data ||
      old.marker != marker ||
      old.origin != origin ||
      old.dividers != dividers ||
      old.line != line;
}
