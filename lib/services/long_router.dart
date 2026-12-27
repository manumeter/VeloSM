import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../core/geo.dart';
import '../core/route_track.dart';
import '../models/tour.dart';
import 'brouter_service.dart';
import 'http.dart';

class RoutingCancelled implements Exception {
  const RoutingCancelled();
}

/// Routes legs of any length. Public BRouter servers abort long searches,
/// under load even medium ones, so this retries, falls back to BRouter's
/// quick approximate search and finally works its way along a rough route:
/// it always plans [horizon] ahead but keeps only the first half, so that the
/// arbitrary end of a search doesn't pull the route off a good way.
class LongRouter {
  final BRouterService brouter;

  /// Rough route showing the way on very long legs.
  final Future<List<LatLng>> Function(LatLng from, LatLng to) rough;
  final Duration retryDelay;

  /// Finished pieces, so that a retry continues where the last try stopped.
  final Map<String, Leg> _done = {};

  /// Straight-line distances up to which a method is tried.
  static const double exactLimit = 80000;
  static const double approximateLimit = 350000;
  static const double horizon = 90000;
  static const double _minHorizon = 12000;

  /// Below this, long cycle routes are not worth a detour.
  static const double _longRoutesFrom = 15000;

  LongRouter(this.brouter, this.rough, {this.retryDelay = const Duration(seconds: 2)});

  Future<Leg> route(LatLng from, LatLng to,
      {required String profile,
      CycleRoutes cycleRoutes = CycleRoutes.off,
      void Function(double progress)? onProgress,
      bool Function()? isCancelled}) async {
    void check() {
      if (isCancelled?.call() ?? false) throw const RoutingCancelled();
    }

    final crow = haversine(from, to);
    if (cycleRoutes == CycleRoutes.long && crow < _longRoutesFrom) cycleRoutes = CycleRoutes.any;

    Future<Leg?> attempt(LatLng a, LatLng b, List<bool> approximate) async {
      final key = '$profile|${cycleRoutes.name}|$a|$b';
      final known = _done[key];
      if (known != null) return known;
      for (var i = 0; i < approximate.length; i++) {
        if (i > 0) await Future<void>.delayed(retryDelay * i);
        check();
        try {
          return _done[key] = await brouter.route(a, b,
              profile: profile,
              cycleRoutes: cycleRoutes,
              approximate: approximate[i]);
        } on ServerBusyException {
          continue;
        }
      }
      return null;
    }

    if (crow <= approximateLimit) {
      final leg = await attempt(
          from, to, crow <= exactLimit ? const [false, true, true] : const [true, true]);
      if (leg != null) return leg;
    }
    check();
    final guide = await rough(from, to);
    if (guide.length < 2) throw const ServiceException('Routing returned no route.');

    final path = RouteTrack.fromLegs([
      Leg(points: [from, ...guide, to])
    ]);
    final legs = <Leg>[];
    var start = from;
    var done = 0.0;
    var ahead = math.min(horizon, path.length * 0.6);
    while (true) {
      onProgress?.call(done / path.length);
      final last = done + ahead * 1.1 >= path.length;
      final leg =
          await attempt(start, last ? to : path.pointAt(done + ahead), const [true, true]);
      if (leg == null) {
        ahead /= 2;
        if (ahead >= _minHorizon) continue;
        throw const ServiceException('The routing server is overloaded at the moment. '
            'Try again in a few minutes; finished parts are kept.');
      }
      if (last) {
        legs.add(leg);
        onProgress?.call(1);
        return joinPieces(legs);
      }
      final kept = leg.splitAtDistance(leg.distance / 2).$1;
      legs.add(kept);
      start = kept.points.last;
      done += ahead / 2;
      ahead = math.min(horizon, ahead * 1.5);
    }
  }

  static Leg joinPieces(List<Leg> legs) {
    var out = legs.first;
    for (final next in legs.skip(1)) {
      final (a, b) = _trimSpur(out, next);
      out = a.join(b);
    }
    return out;
  }

  /// The next search may turn around first, so that the route goes there and back.
  /// Removes that spur between the end of [a] and the start of [b].
  static (Leg, Leg) _trimSpur(Leg a, Leg b) {
    const reach = 5000.0;
    final (head, end) = a.splitAtDistance(math.max(0, a.distance - reach));
    final (start, tail) = b.splitAtDistance(math.min(b.distance, reach));
    final track = RouteTrack.fromLegs([start]);
    if (track.isEmpty) return (a, b);
    var along = 0.0;
    for (var i = 0; i < end.points.length; i++) {
      if (i > 0) along += haversine(end.points[i - 1], end.points[i]);
      final m = track.nearest(end.points[i], radius: 12);
      if (m == null || (end.distance - along) + m.along < 50) continue;
      final a2 = end.splitAtDistance(along).$1;
      final b2 = start.splitAtDistance(m.along).$2;
      return (head.join(a2), b2.join(tail));
    }
    return (a, b);
  }
}
