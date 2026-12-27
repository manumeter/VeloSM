import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../core/route_track.dart';
import '../core/stage_planner.dart';
import '../models/tour.dart';
import 'long_router.dart';

/// Calculates the real way from the route to a place and back.
class DetourService {
  final LongRouter router;

  DetourService(this.router);

  /// Leaves the route up to a few kilometers before the closest point
  /// ([along]) and rejoins it after, within [min]..[max].
  Future<DetourPlan> plan(RouteTrack track, LatLng place, double along, double offset,
      {required String profile, required CycleRoutes cycleRoutes, double min = 0, double? max}) async {
    final reach = (offset * 1.5).clamp(300.0, 4000.0);
    final entry = math.max(min, along - reach);
    final exit = math.min(max ?? track.length, along + reach);
    Future<Leg> go(LatLng a, LatLng b) =>
        router.route(a, b, profile: profile, cycleRoutes: cycleRoutes);
    final approach = await go(track.pointAt(entry), place);
    final departure = await go(place, track.pointAt(exit));
    return trim(track, DetourPlan(entry, exit, approach, departure));
  }

  /// Moves entry and exit to where the way really leaves the route.
  static DetourPlan trim(RouteTrack track, DetourPlan p) {
    double shared(List<LatLng> pts, double from, int direction) {
      var last = from;
      for (final q in pts) {
        final m = track.match(q, previous: track.nearest(track.pointAt(last), radius: 10));
        if (m == null || m.offset > 10 || (m.along - last) * direction < -20) break;
        if ((m.along - last).abs() > 1000) break;
        last = m.along;
      }
      return last;
    }

    final entry = math.min(shared(p.approach.points, p.entry, 1), p.exit);
    final exit = math.max(shared(p.departure.points.reversed.toList(), p.exit, -1), entry);
    Leg cutStart(Leg l, double d) => d < 1 || d >= l.distance ? l : l.splitAtDistance(d).$2;
    Leg cutEnd(Leg l, double d) =>
        d < 1 || d >= l.distance ? l : l.splitAtDistance(l.distance - d).$1;
    final a = entry - p.entry, b = p.exit - exit;
    if (a >= p.approach.distance || b >= p.departure.distance) return p;
    return DetourPlan(entry, exit, cutStart(p.approach, a), cutEnd(p.departure, b));
  }
}
