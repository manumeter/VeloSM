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
/// quick approximate search and finally cuts the leg into short pieces along
/// a rough route.
class LongRouter {
  final BRouterService brouter;

  /// Rough route used to cut very long legs.
  final Future<List<LatLng>> Function(LatLng from, LatLng to) rough;
  final Duration retryDelay;

  /// Finished pieces, so that a retry continues where the last try stopped.
  final Map<String, Leg> _done = {};

  /// Straight-line distances up to which a method is tried.
  static const double exactLimit = 80000;
  static const double approximateLimit = 350000;
  static const double pieceLength = 45000;
  static const double _minPiece = 12000;

  LongRouter(this.brouter, this.rough, {this.retryDelay = const Duration(seconds: 2)});

  Future<Leg> route(LatLng from, LatLng to,
      {required String profile,
      bool stickToCycleRoutes = false,
      void Function(double progress)? onProgress,
      bool Function()? isCancelled}) async {
    void check() {
      if (isCancelled?.call() ?? false) throw const RoutingCancelled();
    }

    Future<Leg?> attempt(LatLng a, LatLng b, List<bool> approximate) async {
      final key = '$profile|$stickToCycleRoutes|$a|$b';
      final known = _done[key];
      if (known != null) return known;
      for (var i = 0; i < approximate.length; i++) {
        if (i > 0) await Future<void>.delayed(retryDelay * i);
        check();
        try {
          return _done[key] = await brouter.route(a, b,
              profile: profile,
              stickToCycleRoutes: stickToCycleRoutes,
              approximate: approximate[i]);
        } on ServerBusyException {
          continue;
        }
      }
      return null;
    }

    final crow = haversine(from, to);
    if (crow <= approximateLimit) {
      final leg = await attempt(
          from, to, crow <= exactLimit ? const [false, true, true] : const [true, true, true]);
      if (leg != null) return leg;
    }
    check();
    final guide = await rough(from, to);
    if (guide.length < 2) throw const ServiceException('Routing returned no route.');

    Future<List<Leg>> pieces(List<LatLng> part, void Function(double) progress) async {
      final leg = await attempt(part.first, part.last, const [false, true]);
      if (leg != null) {
        progress(1);
        return [leg];
      }
      final halves = cut(part, 2);
      if (halves.length < 2 || haversine(part.first, part.last) < _minPiece) {
        throw const ServiceException('The routing server is overloaded at the moment. '
            'Try again in a few minutes; finished parts are kept.');
      }
      return [
        ...await pieces(halves[0], (p) => progress(p / 2)),
        ...await pieces(halves[1], (p) => progress(0.5 + p / 2)),
      ];
    }

    final path = [from, ...guide, to];
    final parts = cut(path, math.max(crow > _minPiece ? 2 : 1, (_length(path) / pieceLength).ceil()));
    final legs = <Leg>[];
    for (var i = 0; i < parts.length; i++) {
      onProgress?.call(i / parts.length);
      legs.addAll(await pieces(parts[i], (p) => onProgress?.call((i + p) / parts.length)));
    }
    return joinPieces(legs);
  }

  static double _length(List<LatLng> pts) {
    var d = 0.0;
    for (var i = 1; i < pts.length; i++) {
      d += haversine(pts[i - 1], pts[i]);
    }
    return d;
  }

  /// Cuts [path] into [n] parts of similar length that share their ends.
  static List<List<LatLng>> cut(List<LatLng> path, int n) {
    final step = _length(path) / n;
    final out = <List<LatLng>>[];
    var cur = [path.first];
    var d = 0.0;
    for (var i = 1; i < path.length; i++) {
      d += haversine(path[i - 1], path[i]);
      cur.add(path[i]);
      if (d >= step * (out.length + 1) && out.length < n - 1 && i < path.length - 1) {
        out.add(cur);
        cur = [path[i]];
      }
    }
    out.add(cur);
    return out;
  }

  static Leg joinPieces(List<Leg> legs) {
    var out = legs.first;
    for (final next in legs.skip(1)) {
      final (a, b) = _trimSpur(out, next);
      out = a.join(b);
    }
    return out;
  }

  /// Cut points may lie off the best route, so that it goes there and back.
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
