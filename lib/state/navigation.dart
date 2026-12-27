import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../core/geo.dart';
import '../core/route_sections.dart';
import '../core/route_track.dart';
import '../models/poi.dart';
import '../models/tour.dart';
import 'app_state.dart';
import 'poi_manager.dart';
import 'tour_editor.dart';

/// Live state while riding a tour: GPS position matched to the route,
/// progress, next turn and the POIs coming up.
class NavigationController extends ChangeNotifier {
  final AppState app;
  final TourEditor editor;
  final PoiManager pois;

  StreamSubscription<Position>? _sub;
  Timer? _simTimer;
  LatLng? position;
  double? heading;
  double? speed;
  RouteMatch? match;
  String? error;
  bool simulating = false;

  /// Progress on the route; stays put while the rider is somewhere else.
  double? _progress;

  /// Positions since the route was left.
  final List<LatLng> _ridden = [];

  /// Distance beyond which the rider counts as off route.
  static const double offRouteDistance = 75;

  /// Closer to an overnight stop than this, the rider has arrived.
  static const double atNight = 300;

  /// How far ahead to look for day stops at most.
  double lookAhead = 200000;

  List<PoiOnRoute> upcoming = const [];
  Object? _upcomingKey;
  DateTime _lastAutoFetch = DateTime.fromMillisecondsSinceEpoch(0);

  NavigationController({required this.app, required this.editor, required this.pois}) {
    pois.addListener(_poisChanged);
    app.settings.addListener(_poisChanged);
    editor.addListener(_tourChanged);
  }

  Tour get tour => editor.tour;

  RouteTrack get track => editor.track;

  double get along => _progress ?? match?.along ?? 0;

  bool get onRoute => match != null && match!.offset <= offRouteDistance;

  bool get offRoute => position != null && !onRoute;

  double get remaining => track.length - along;

  /// The signposted section being ridden and the ones after it.
  List<RouteSection> get sectionsAhead {
    final all = editor.sections;
    final i = sectionIndexAt(all, along);
    return i < 0 ? const [] : all.sublist(i);
  }

  Stage? get currentStage {
    final stages = tour.stages;
    if (stages.isEmpty) return null;
    for (final s in stages) {
      if (along < s.startOffset + s.distance) return s;
    }
    return stages.last;
  }

  /// The day whose night comes next. Stays the same while being there.
  Stage? get tonight => _nightAfter(along - atNight);

  /// Distance of the end of [s] from the rider; 0 when there.
  double distanceTo(Stage s) {
    final d = s.startOffset + s.distance - along;
    return d.abs() < atNight ? 0 : d;
  }

  /// The night up to which day stops are looked for, if one is in reach.
  Stage? get dayStopsNight {
    final s = _nightAfter(along + atNight);
    return s != null && s.startOffset + s.distance <= along + lookAhead ? s : null;
  }

  /// Day stops are looked for until the next night, else [lookAhead].
  double get dayStopsEnd {
    final s = dayStopsNight;
    return s == null ? math.min(along + lookAhead, track.length) : s.startOffset + s.distance;
  }

  Stage? _nightAfter(double d) {
    for (final s in tour.stages) {
      if (s.end.overnight && s.startOffset + s.distance > d) return s;
    }
    return null;
  }

  double get stageRemaining {
    final s = currentStage;
    if (s == null) return 0;
    return (s.startOffset + s.distance - along).clamp(0, double.infinity);
  }

  RouteHint? get nextHint => onRoute ? track.nextHint(along) : null;

  /// Starts GPS tracking. Returns false if location is unavailable.
  Future<bool> start() async {
    error = null;
    if (!await Geolocator.isLocationServiceEnabled()) {
      error = 'Location services are disabled.';
      notifyListeners();
      return false;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      error = 'Location permission denied.';
      notifyListeners();
      return false;
    }
    final LocationSettings settings;
    if (defaultTargetPlatform == TargetPlatform.android) {
      settings = AndroidSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 5,
        intervalDuration: const Duration(seconds: 2),
        foregroundNotificationConfig: ForegroundNotificationConfig(
          notificationTitle: 'VeloSM navigation',
          notificationText: 'Following "${tour.name}"',
          setOngoing: true,
          enableWakeLock: true,
        ),
      );
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      settings = AppleSettings(
        accuracy: LocationAccuracy.best,
        activityType: ActivityType.fitness,
        distanceFilter: 5,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
        allowBackgroundLocationUpdates: true,
      );
    } else {
      settings = const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 5);
    }
    await _sub?.cancel();
    _sub = Geolocator.getPositionStream(locationSettings: settings).listen(
      (p) {
        if (simulating) return;
        update(LatLng(p.latitude, p.longitude),
            heading: p.heading >= 0 ? p.heading : null, speed: p.speed);
      },
      onError: (Object e) {
        error = 'Location error: $e';
        notifyListeners();
      },
    );
    return true;
  }

  /// Feeds a new position (from GPS or the simulator).
  void update(LatLng p, {double? heading, double? speed}) {
    final prev = position;
    position = p;
    this.speed = speed;
    // The GPS course is random while standing still.
    if (heading != null && (speed ?? 0) > 0.8) {
      this.heading = heading;
    } else if (prev != null && haversine(prev, p) > 4) {
      this.heading = bearing(prev, p);
    }
    match = track.match(p, previous: match);
    if (onRoute) {
      _progress = match!.along;
      _ridden.clear();
    } else if (_ridden.isEmpty || haversine(_ridden.last, p) > 15) {
      _ridden.add(p);
    }
    _refreshUpcoming();
    _maybeAutoFetch();
    notifyListeners();
  }

  void _poisChanged() {
    _refreshUpcoming();
    notifyListeners();
  }

  int _revision = -1;

  void _tourChanged() {
    if (_revision != tour.revision) {
      _revision = tour.revision;
      final p = position;
      if (p != null) _rematch(p, along);
    }
    _refreshUpcoming();
    notifyListeners();
  }

  /// Finds the position again after the route has changed.
  void _rematch(LatLng p, double expected) {
    final passes = track.passesNear(p, offRouteDistance);
    if (passes.isEmpty) {
      match = track.match(p);
      return;
    }
    match = passes.reduce(
        (a, b) => (a.along - expected).abs() <= (b.along - expected).abs() ? a : b);
    _progress = match!.along;
    _ridden.clear();
  }

  void _refreshUpcoming() {
    final cat = app.settings.lookFor;
    final all = pois.placed(track);
    final end = dayStopsEnd;
    final key = (cat, all, (along / 25).round(), end);
    if (key == _upcomingKey) return;
    _upcomingKey = key;
    upcoming = [
      if (cat != null)
        for (final e in all)
          if (e.poi.category == cat && e.along >= along - 30 && e.along <= end + 50) e,
    ];
  }

  /// Kinds of places kept downloaded for the road ahead.
  Set<String> get _wanted =>
      {...app.settings.poiCategories, if (app.settings.lookFor != null) app.settings.lookFor!};

  /// Keeps the next ~60 km of POIs downloaded while online.
  void _maybeAutoFetch() {
    if (pois.downloading || !pois.loaded) return;
    if (DateTime.now().difference(_lastAutoFetch) < const Duration(minutes: 3)) return;
    final to = along + 60000;
    if (pois.covered(track, _wanted, from: along, to: to)) return;
    _lastAutoFetch = DateTime.now();
    unawaited(pois.download(track, _wanted, from: along, to: to));
  }

  /// Loads the places currently looked for on the road ahead.
  Future<void> fetchLookFor() async {
    final cat = app.settings.lookFor;
    _refreshUpcoming();
    notifyListeners();
    if (cat == null) return;
    await pois.download(track, {cat}, from: along, to: dayStopsEnd);
  }

  /// Distance where a new route would meet the tour again: a bit ahead of
  /// the closest point, but never past the next overnight stop.
  double get rejoinAt {
    final off = match?.offset ?? 1000;
    final base = math.max(along, match?.along ?? 0);
    return math.min(base + (off * 2).clamp(500, 5000), _stopAfter(along));
  }

  double _stopAfter(double d) {
    for (final s in tour.stages) {
      if (s.startOffset + s.distance > d + 1) return s.startOffset + s.distance;
    }
    return track.length;
  }

  /// End of the current leg: the next waypoint of the tour.
  double get nextWaypointAt {
    var d = 0.0;
    for (var i = 0; i < tour.legs.length; i++) {
      d += tour.legs[i]?.distance ??
          haversine(tour.waypoints[i].position, tour.waypoints[i + 1].position);
      if (d > along + 50) return d;
    }
    return track.length;
  }

  /// Calculates a new route from here to the tour at [rejoin] and makes it
  /// (with the way ridden since leaving the route) part of the tour.
  Future<void> reroute(double rejoin) async {
    final here = position;
    if (here == null) return;
    final leave = _progress ?? along;
    final revision = tour.revision;
    final fresh = await editor.router.route(here, track.pointAt(rejoin),
        profile: tour.profile, cycleRoutes: tour.cycleRoutes);
    if (tour.revision != revision) return;
    final ridden = [..._ridden, here];
    var length = 0.0;
    var last = track.pointAt(leave);
    for (final p in ridden) {
      length += haversine(last, p);
      last = p;
    }
    _revision = tour.revision + 1;
    editor.applyReroute(
        leave: leave, rejoin: math.max(rejoin, leave), ridden: ridden, fresh: fresh);
    _rematch(position!, leave + length);
    _refreshUpcoming();
    notifyListeners();
  }

  /// Rides along the route at [kmh] (for trying the app without GPS).
  void simulate({double kmh = 60, double? startAt}) {
    stopSimulation();
    simulating = true;
    var d = startAt ?? along;
    _simTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      d += kmh / 3.6;
      if (d >= track.length) {
        stopSimulation();
        return;
      }
      update(track.pointAt(d), speed: kmh / 3.6);
    });
    update(track.pointAt(d));
  }

  void stopSimulation() {
    _simTimer?.cancel();
    _simTimer = null;
    simulating = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _simTimer?.cancel();
    editor.removeListener(_tourChanged);
    pois.removeListener(_poisChanged);
    app.settings.removeListener(_poisChanged);
    super.dispose();
  }
}
