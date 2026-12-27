import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:uuid/uuid.dart';

import '../core/geo.dart';
import '../core/route_sections.dart';
import '../core/route_track.dart';
import '../core/stage_planner.dart';
import '../models/poi.dart';
import '../models/tour.dart';
import '../services/detour_service.dart';
import '../services/long_router.dart';
import 'app_state.dart';

const _uuid = Uuid();

/// Editing session for one tour: waypoint changes, background routing of
/// changed legs, overnight stops, signposted routes and autosave.
class TourEditor extends ChangeNotifier {
  final AppState app;
  final Tour tour;

  /// Routing errors keyed by "fromWaypointId>toWaypointId".
  final Map<String, String> legErrors = {};
  bool _routing = false;
  bool _disposed = false;
  Timer? _saveTimer;
  RouteTrack? _track;
  int _trackRevision = -1;

  late final LongRouter router = app.newRouter();
  late final DetourService detours = DetourService(router);

  /// Progress of the leg being routed (0..1), if it is routed in pieces.
  double? legProgress;

  bool lookingUpSigns = false;
  String? signError;
  List<RouteSection>? _sections;
  Object? _sectionsKey;

  TourEditor(this.app, this.tour);

  bool get routing => _routing;

  int get missingLegs => tour.legs.where((l) => l == null).length;

  RouteTrack get track {
    if (_track == null || _trackRevision != tour.revision) {
      _track = RouteTrack.fromTour(tour);
      _trackRevision = tour.revision;
    }
    return _track!;
  }

  /// Which signposted routes the tour follows.
  List<RouteSection> get sections {
    final key = (tour.revision, tour.legs.where((l) => l?.signs == null).length);
    if (_sections == null || _sectionsKey != key) {
      _sections = buildSections(tour);
      _sectionsKey = key;
    }
    return _sections!;
  }

  bool get signsMissing => tour.legs.any(_needsSigns);

  static bool _needsSigns(Leg? l) =>
      l != null && l.signs == null && l.source != LegSource.straight;

  String legKey(int i) => '${tour.waypoints[i].id}>${tour.waypoints[i + 1].id}';

  String? legError(int i) => legErrors[legKey(i)];

  void _changed({bool reroute = true, bool geometry = true}) {
    tour.touch(geometry: geometry);
    notifyListeners();
    _scheduleSave();
    if (reroute) unawaited(routeMissing());
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), save);
  }

  Future<void> save() async {
    _saveTimer?.cancel();
    await app.save(tour);
  }

  void addWaypoint(LatLng p, {String? name}) {
    tour.waypoints.add(Waypoint(id: _uuid.v4(), position: p, name: name));
    _changed();
  }

  void addAsStart(LatLng p, {String? name}) {
    tour.waypoints.insert(0, Waypoint(id: _uuid.v4(), position: p, name: name));
    tour.legs.insert(0, null);
    _changed();
  }

  /// Index of the leg passing closest to [p] (within [radius] meters).
  int? nearestLeg(LatLng p, {double radius = 3000}) {
    if (tour.legs.isEmpty) return null;
    final m = track.nearest(p, radius: radius);
    if (m == null) return null;
    var leg = 0;
    for (var i = 0; i < track.legStarts.length; i++) {
      if (track.legStarts[i] <= m.segment) leg = i;
    }
    return leg.clamp(0, tour.legs.length - 1);
  }

  /// The leg where visiting [p] adds the least distance.
  int? bestLeg(LatLng p) {
    final near = nearestLeg(p);
    if (near != null || tour.legs.isEmpty) return near;
    final w = tour.waypoints;
    double extra(int i) =>
        haversine(w[i].position, p) +
        haversine(p, w[i + 1].position) -
        haversine(w[i].position, w[i + 1].position);
    var best = 0;
    for (var i = 1; i < tour.legs.length; i++) {
      if (extra(i) < extra(best)) best = i;
    }
    return best;
  }

  /// Inserts a via point into leg [legIndex]; both halves get re-routed.
  void insertWaypoint(int legIndex, LatLng p, {String? name}) {
    tour.waypoints.insert(legIndex + 1, Waypoint(id: _uuid.v4(), position: p, name: name));
    tour.legs[legIndex] = null;
    tour.legs.insert(legIndex + 1, null);
    _changed();
  }

  void moveWaypoint(int i, LatLng p) {
    final w = tour.waypoints[i]
      ..position = p
      ..onRoute = false
      ..detour = null;
    if (!Poi.isOwn(w.poiId)) {
      w
        ..poiId = null
        ..category = null;
    }
    if (i > 0) tour.legs[i - 1] = null;
    if (i < tour.legs.length) tour.legs[i] = null;
    _changed();
  }

  void removeWaypoint(int i) {
    StagePlanner.removeWaypoint(tour, i);
    _changed();
  }

  void toggleOvernight(int i) {
    if (i <= 0 || i >= tour.waypoints.length - 1) return;
    final w = tour.waypoints[i];
    if (w.overnight && (w.onRoute || w.detour != null || w.poiId != null)) {
      removeWaypoint(i);
      return;
    }
    w.overnight = !w.overnight;
    _changed(reroute: false, geometry: false);
  }

  /// Visits the waypoints in the order of [ids]; others are removed. Keeps the
  /// ways between places that stay neighbors. Returns how many ends of days
  /// without a place were dropped because the route no longer leads there.
  int setOrder(List<String> ids) {
    final old = tour.waypoints;
    final ways = {
      for (var i = 0; i < tour.legs.length; i++) (old[i].id, old[i + 1].id): tour.legs[i],
    };
    final byId = {for (final w in old) w.id: w};
    final order = [for (final id in ids) byId[id]!];

    /// Whether the way from place [i] to the next one is still the same.
    bool kept(int i) => i < 0 || i + 1 >= order.length || ways[(order[i].id, order[i + 1].id)] != null;
    bool stays(int i) => kept(i - 1) && kept(i);
    final lost = {
      for (final (i, w) in order.indexed)
        if (w.overnight && w.poiId == null && w.name == null && !stays(i)) w,
    };
    for (final (i, w) in order.indexed) {
      if (stays(i)) continue;
      w
        ..onRoute = false
        ..detour = null;
    }
    order.removeWhere(lost.contains);
    order.first.overnight = false;
    order.last.overnight = false;
    tour.waypoints
      ..clear()
      ..addAll(order);
    tour.legs
      ..clear()
      ..addAll([
        for (var i = 1; i < order.length; i++) ways[(order[i - 1].id, order[i].id)],
      ]);
    legErrors.clear();
    _changed();
    return lost.length;
  }

  void renameWaypoint(int i, String? name) {
    tour.waypoints[i].name = (name == null || name.trim().isEmpty) ? null : name.trim();
    _changed(reroute: false, geometry: false);
  }

  void renameTour(String name) {
    if (name.trim().isEmpty) return;
    tour.name = name.trim();
    _changed(reroute: false, geometry: false);
  }

  void setStartDate(DateTime? d) {
    tour.startDate = d;
    _changed(reroute: false, geometry: false);
  }

  /// Changes the routing profile and recalculates all routed legs.
  void setProfile(String profile, CycleRoutes cycleRoutes) {
    tour.profile = profile;
    tour.cycleRoutes = cycleRoutes;
    for (var i = 0; i < tour.legs.length; i++) {
      if (tour.legs[i]?.source == LegSource.routed) tour.legs[i] = null;
    }
    legErrors.clear();
    _changed();
  }

  void reverse() {
    final wps = tour.waypoints.reversed.toList();
    final legs = [
      for (final l in tour.legs.reversed)
        l == null || l.source == LegSource.routed
            ? null // One-way streets: the reverse direction must be re-routed.
            : l.reversed(),
    ];
    // Overnight flags belong to positions; keep them on the same places.
    tour.waypoints
      ..clear()
      ..addAll(wps);
    tour.legs
      ..clear()
      ..addAll(legs);
    for (final w in wps) {
      w.detour = null;
    }
    if (wps.isNotEmpty) {
      wps.first.overnight = false;
      wps.last.overnight = false;
    }
    legErrors.clear();
    _changed();
  }

  void useStraightLine(int i) {
    legErrors.remove(legKey(i));
    tour.legs[i] = Leg.straight(tour.waypoints[i].position, tour.waypoints[i + 1].position);
    _changed(reroute: false);
  }

  void retryLeg(int i) {
    legErrors.remove(legKey(i));
    tour.legs[i] = null;
    _changed();
  }

  /// Splits the route at [along] and marks the point as an overnight stop.
  void endDayAt(double along, {String? name}) {
    StagePlanner.splitAt(tour, along, name: name);
    _changed(reroute: false);
  }

  /// Makes a place an overnight stop and leads the route there. Without a
  /// connection the day ends on the route next to it; returns false then.
  Future<bool> sleepAt(PoiOnRoute p) async {
    final poi = p.poi;
    var exact = true;
    Waypoint? done;
    if (p.offset > 40) {
      final revision = tour.revision;
      final at = StagePlanner.locate(tour, p.along);
      final leg = at == null ? null : tour.legs[at.$1];
      if (leg != null) {
        try {
          final plan = await detours.plan(track, poi.position, p.along, p.offset,
              profile: tour.profile,
              cycleRoutes: tour.cycleRoutes,
              min: at!.$2,
              max: at.$2 + leg.distance);
          if (tour.revision == revision) {
            done = StagePlanner.insertStay(tour, plan, poi.position,
                name: poi.name, poiId: poi.id, category: poi.category);
          }
        } catch (_) {
          exact = false;
          if (Poi.isOwn(poi.id) && tour.revision == revision) done = _straightTo(p, leg);
        }
      }
    }
    done ??= StagePlanner.splitAt(tour, p.along,
        name: poi.name, poiId: poi.id, category: poi.category);
    _changed(reroute: false);
    unawaited(lookUpSigns());
    return exact && done != null;
  }

  /// Leads the route to a place without roads, which no map could show again.
  Waypoint? _straightTo(PoiOnRoute p, Leg leg) {
    final poi = p.poi, exit = track.pointAt(p.along);
    final elevations =
        leg.hasElevation ? List.filled(2, track.elevationAt(p.along)) : const <double>[];
    Leg line(LatLng a, LatLng b) => Leg(points: [a, b], elevations: elevations);
    return StagePlanner.insertStay(
        tour, DetourPlan(p.along, p.along, line(exit, poi.position), line(poi.position, exit)),
        poi.position, name: poi.name, poiId: poi.id, category: poi.category);
  }

  /// Moves the night at waypoint [id] to another place. Keeps it and throws
  /// if the route can't be led there.
  Future<bool> replaceNight(String id, PoiOnRoute p) async {
    final i = tour.waypoints.indexWhere((w) => w.id == id);
    if (i < 0) return sleepAt(p);
    final old = tour.waypoints[i];
    if (old.poiId == p.poi.id) return true;
    final waypoints = [...tour.waypoints], legs = [...tour.legs];
    toggleOvernight(i);
    await routeMissing();
    // The way to the old place is gone, so all distances have changed.
    var passes = track.passesNear(
        p.poi.position, p.poi.cat.radius * app.settings.poiRadiusFactor);
    if (passes.isEmpty) passes = [?track.nearest(p.poi.position, radius: 20000)];
    if (passes.isNotEmpty) {
      final m = passes.reduce(
          (a, b) => (a.along - p.along).abs() <= (b.along - p.along).abs() ? a : b);
      final exact = await sleepAt(PoiOnRoute(p.poi, m.along, m.offset));
      if (tour.waypoints.any((w) => w.overnight && w.poiId == p.poi.id)) return exact;
    }
    old.overnight = true;
    tour.waypoints
      ..clear()
      ..addAll(waypoints);
    tour.legs
      ..clear()
      ..addAll(legs);
    _changed();
    throw Exception('No route to ${p.poi.name}');
  }

  /// See [StagePlanner.reroute].
  void applyReroute(
      {required double leave,
      required double rejoin,
      required List<LatLng> ridden,
      required Leg fresh}) {
    StagePlanner.reroute(tour, leave: leave, rejoin: rejoin, ridden: ridden, fresh: fresh);
    _changed(reroute: false);
    unawaited(save());
    unawaited(lookUpSigns());
  }

  /// Finds the signposted routes of all legs that don't have them yet.
  Future<void> lookUpSigns() async {
    if (lookingUpSigns || !signsMissing || _disposed) return;
    lookingUpSigns = true;
    signError = null;
    notifyListeners();
    try {
      while (!_disposed) {
        final leg = tour.legs.where(_needsSigns).firstOrNull;
        if (leg == null) break;
        final runs = await app.signs.lookUp(leg,
            isCancelled: () => _disposed || !tour.legs.contains(leg));
        final i = tour.legs.indexOf(leg);
        if (i < 0 || _disposed) continue;
        tour.legs[i] = leg.withSigns(runs);
        for (final id in {for (final r in runs) r.sign.symbol}.whereType<String>()) {
          unawaited(app.symbols.load(id));
        }
        _changed(reroute: false, geometry: false);
      }
    } catch (e) {
      signError = e.toString();
    } finally {
      lookingUpSigns = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Routes every missing leg, one at a time. Results are matched back by
  /// waypoint ids, so editing while routing is safe.
  Future<void> routeMissing() =>
      _routing ? _run ?? Future.value() : _run = _routeMissing();

  Future<void>? _run;

  Future<void> _routeMissing() async {
    _routing = true;
    notifyListeners();
    try {
      while (!_disposed) {
        var i = -1;
        for (var k = 0; k < tour.legs.length; k++) {
          if (tour.legs[k] == null && !legErrors.containsKey(legKey(k))) {
            i = k;
            break;
          }
        }
        if (i < 0) break;
        final key = legKey(i);
        final from = tour.waypoints[i].position;
        final to = tour.waypoints[i + 1].position;
        try {
          final profile = tour.profile;
          final cycleRoutes = tour.cycleRoutes;
          legProgress = null;
          final leg = await router.route(from, to,
              profile: profile,
              cycleRoutes: cycleRoutes,
              onProgress: (p) {
                legProgress = p;
                if (!_disposed) notifyListeners();
              },
              isCancelled: () =>
                  _disposed ||
                  _findLeg(key, from, to) == null ||
                  tour.profile != profile ||
                  tour.cycleRoutes != cycleRoutes);
          if (tour.profile != profile || tour.cycleRoutes != cycleRoutes) continue;
          final j = _findLeg(key, from, to);
          if (j != null && tour.legs[j] == null) {
            tour.legs[j] = leg;
            tour.touch();
            _scheduleSave();
          }
        } on RoutingCancelled {
          continue;
        } catch (e) {
          if (_findLeg(key, from, to) != null) legErrors[key] = e.toString();
        }
        if (!_disposed) notifyListeners();
      }
    } finally {
      _routing = false;
      legProgress = null;
      if (!_disposed) notifyListeners();
      unawaited(lookUpSigns());
    }
  }

  int? _findLeg(String key, LatLng from, LatLng to) {
    for (var k = 0; k < tour.legs.length; k++) {
      if (legKey(k) == key &&
          tour.waypoints[k].position == from &&
          tour.waypoints[k + 1].position == to) {
        return k;
      }
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    if (_saveTimer?.isActive ?? false) unawaited(save());
    _saveTimer?.cancel();
    super.dispose();
  }
}
