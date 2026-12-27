import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:uuid/uuid.dart';

import '../models/tour.dart';
import 'geo.dart';
import 'route_track.dart';

const _uuid = Uuid();

/// Leaving the route at [entry] to visit a place and rejoining it at [exit]
/// (distances from the tour start).
class DetourPlan {
  final double entry;
  final double exit;
  final Leg approach;
  final Leg departure;

  const DetourPlan(this.entry, this.exit, this.approach, this.departure);

  /// Extra riding compared to staying on the route.
  double get extraDistance =>
      math.max(0, approach.distance + departure.distance - (exit - entry));

  double extraAscent(RouteTrack track) => math.max(
      0, approach.climb.ascent + departure.climb.ascent - track.ascentBetween(entry, exit));
}

/// Operations on the route of a tour that don't need the routing service.
class StagePlanner {
  /// Leg containing [along] (distance from tour start) and the leg's offset.
  static (int, double)? locate(Tour tour, double along) {
    var offset = 0.0;
    for (var li = 0; li < tour.legs.length; li++) {
      final len = tour.legs[li]?.distance ??
          haversine(tour.waypoints[li].position, tour.waypoints[li + 1].position);
      if (along <= offset + len || li == tour.legs.length - 1) return (li, offset);
      offset += len;
    }
    return null;
  }

  /// Splits the leg containing [along] and inserts a new waypoint there.
  /// Returns the new waypoint, or null if the leg is not routed yet. Next to
  /// an existing waypoint, that one is marked instead.
  static Waypoint? splitAt(Tour tour, double along,
      {bool overnight = true, String? name, String? poiId, String? category}) {
    final at = locate(tour, along);
    if (at == null) return null;
    final (li, offset) = at;
    final leg = tour.legs[li];
    final len = leg?.distance ??
        haversine(tour.waypoints[li].position, tour.waypoints[li + 1].position);
    final local = along - offset;
    if (local < 50 || len - local < 50) {
      final wi = local < 50 ? li : li + 1;
      final wp = tour.waypoints[wi];
      if (wi == 0 || wi == tour.waypoints.length - 1) return wp;
      wp.overnight = overnight;
      wp.name = name ?? wp.name;
      wp.poiId = poiId ?? wp.poiId;
      wp.category = category ?? wp.category;
      tour.touch();
      return wp;
    }
    if (leg == null) return null;
    final (a, b) = leg.splitAtDistance(local);
    final wp = Waypoint(
      id: _uuid.v4(),
      position: b.points.first,
      overnight: overnight,
      onRoute: true,
      name: name,
      poiId: poiId,
      category: category,
    );
    tour.waypoints.insert(li + 1, wp);
    tour.legs[li] = a;
    tour.legs.insert(li + 1, b);
    tour.touch();
    return wp;
  }

  /// Leads the route via an overnight place next to it. [plan] must lie
  /// within one leg.
  static Waypoint? insertStay(Tour tour, DetourPlan plan, LatLng position,
      {String? name, String? poiId, String? category}) {
    final at = locate(tour, plan.entry);
    if (at == null) return null;
    final (li, offset) = at;
    final leg = tour.legs[li];
    if (leg == null || plan.exit > offset + leg.distance + 1) return null;
    final (head, rest) = leg.splitAtDistance(plan.entry - offset);
    final (bypass, tail) = rest.splitAtDistance(plan.exit - plan.entry);
    final wp = Waypoint(
      id: _uuid.v4(),
      position: position,
      overnight: true,
      name: name,
      poiId: poiId,
      category: category,
      detour: StayDetour(bypass, plan.approach.distance, plan.departure.distance),
    );
    tour.waypoints.insert(li + 1, wp);
    tour.legs[li] = head.join(plan.approach);
    tour.legs.insert(li + 1, plan.departure.join(tail));
    tour.touch();
    return wp;
  }

  /// Removes waypoint [i]. Routes that don't depend on it are kept; otherwise
  /// the joined leg becomes null and has to be routed again.
  static void removeWaypoint(Tour tour, int i) {
    final wps = tour.waypoints, legs = tour.legs;
    if (i == 0 || i == wps.length - 1) {
      wps.removeAt(i);
      if (legs.isNotEmpty) legs.removeAt(i == 0 ? 0 : legs.length - 1);
    } else {
      final wp = wps[i];
      final a = legs[i - 1], b = legs[i];
      Leg? joined;
      if (a != null && b != null) {
        final imported = a.source != LegSource.routed && b.source != LegSource.routed;
        joined = _restore(a, b, wp.detour) ?? (wp.onRoute || imported ? a.join(b) : null);
      }
      wps.removeAt(i);
      legs.removeAt(i);
      legs[i - 1] = joined;
    }
    tour.touch();
  }

  static Leg? _restore(Leg a, Leg b, StayDetour? d) {
    if (d == null || a.distance < d.approach - 1 || b.distance < d.departure - 1) return null;
    final head = a.splitAtDistance(a.distance - d.approach).$1;
    final tail = b.splitAtDistance(d.departure).$2;
    if (haversine(head.points.last, d.bypass.points.first) > 30 ||
        haversine(d.bypass.points.last, tail.points.first) > 30) {
      return null; // The surrounding route has changed since.
    }
    return head.join(d.bypass).join(tail);
  }

  /// Replaces the route between [leave] and [rejoin] by what was actually
  /// ridden ([ridden], ending at the current position) plus the new route
  /// [fresh]. Waypoints in between are dropped.
  static void reroute(Tour tour,
      {required double leave,
      required double rejoin,
      required List<LatLng> ridden,
      required Leg fresh}) {
    final (li, offI) = locate(tour, leave)!;
    final (lj, offJ) = locate(tour, rejoin)!;
    Leg leg(int i) =>
        tour.legs[i] ??
        Leg.straight(tour.waypoints[i].position, tour.waypoints[i + 1].position);
    final legI = leg(li), legJ = leg(lj);
    final head = legI.splitAtDistance(leave - offI).$1;
    final tail = legJ.splitAtDistance(rejoin - offJ).$2;
    final path = [head.points.last, ...ridden, fresh.points.first];
    final keep = simplifyIndices(path, 5);
    final past = head.join(
        Leg(points: [for (final i in keep) path[i]], source: LegSource.track));
    tour.waypoints.replaceRange(li + 1, lj + 1, [
      Waypoint(id: _uuid.v4(), position: fresh.points.first, onRoute: true),
    ]);
    tour.legs.replaceRange(li, lj + 1, [past, fresh.join(tail)]);
    tour.touch();
  }
}
