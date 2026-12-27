import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../models/route_sign.dart';
import 'geo.dart';

/// Samples a line every [step] meters: (distance from start, point).
List<(double, LatLng)> sampleLine(List<LatLng> pts, double step) {
  final out = <(double, LatLng)>[(0, pts.first)];
  var done = 0.0, next = step;
  for (var i = 1; i < pts.length; i++) {
    final len = haversine(pts[i - 1], pts[i]);
    while (len > 0 && next <= done + len) {
      out.add((next, lerpLatLng(pts[i - 1], pts[i], (next - done) / len)));
      next += step;
    }
    done += len;
  }
  return out;
}

/// Finds the stretches of [samples] that run along [lines] (within
/// [tolerance] meters). Gaps up to [bridge] meters are closed.
List<SignRun> matchRuns(
    List<(double, LatLng)> samples, List<List<LatLng>> lines, RouteSign sign,
    {double tolerance = 25, double bridge = 300, double minLength = 150}) {
  const cell = 0.002;
  int key(double lat, double lon) =>
      ((lat + 90) / cell).floor() * 200000 + ((lon + 180) / cell).floor();
  final grid = <int, List<(LatLng, LatLng)>>{};
  for (final l in lines) {
    for (var i = 1; i < l.length; i++) {
      final b = GeoBounds.of([l[i - 1], l[i]]).expanded(tolerance);
      for (var y = (b.south / cell).floor(); y <= (b.north / cell).floor(); y++) {
        for (var x = (b.west / cell).floor(); x <= (b.east / cell).floor(); x++) {
          (grid[key((y + 0.5) * cell, (x + 0.5) * cell)] ??= []).add((l[i - 1], l[i]));
        }
      }
    }
  }
  final out = <SignRun>[];
  double? from;
  var to = 0.0;
  void flush() {
    if (from != null && to - from! >= minLength) out.add(SignRun(from!, to, sign));
    from = null;
  }

  for (final (d, p) in samples) {
    final near = grid[key(p.latitude, p.longitude)]
            ?.any((s) => projectOnSegment(p, s.$1, s.$2).distance <= tolerance) ??
        false;
    if (!near) continue;
    if (from != null && d - to > bridge) flush();
    from ??= d;
    to = math.max(to, d);
  }
  flush();
  return out;
}
