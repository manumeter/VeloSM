import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:velosm/core/geo.dart';
import 'package:velosm/core/gpx.dart';
import 'package:velosm/core/route_track.dart';
import 'package:velosm/core/stage_planner.dart';
import 'package:velosm/models/tour.dart';

import 'core_test.dart' show northLine;

/// A 300 km straight tour made of three 100 km routed legs.
Tour sampleTour() {
  final line = northLine(const LatLng(45, 8), 3001, 100);
  final wps = [
    for (final i in [0, 1000, 2000, 3000]) Waypoint(id: 'w$i', position: line[i]),
  ];
  return Tour(
    id: 't1',
    name: 'Sample',
    waypoints: wps,
    legs: [
      for (final i in [0, 1000, 2000])
        Leg(
          points: line.sublist(i, i + 1001),
          elevations: [for (var k = 0; k <= 1000; k++) 400.0 + (k % 200 < 100 ? k % 100 : 100 - k % 100)],
        ),
    ],
  );
}

void main() {
  test('tours of earlier versions keep their routing', () {
    final json = sampleTour().toJson()..remove('cycleRoutes');
    expect(Tour.fromJson({...json, 'stickToCycleRoutes': true}).cycleRoutes, CycleRoutes.any);
    expect(Tour.fromJson({...json, 'stickToCycleRoutes': false}).cycleRoutes, CycleRoutes.off);
    expect(Tour.fromJson(sampleTour().toJson()).cycleRoutes, CycleRoutes.long);
  });

  test('stages follow overnight flags', () {
    final t = sampleTour();
    expect(t.stages.length, 1);
    t.waypoints[1].overnight = true;
    final s = t.stages;
    expect(s.length, 2);
    expect(s[0].distance, closeTo(100000, 50));
    expect(s[1].distance, closeTo(200000, 100));
    expect(s[1].startOffset, closeTo(100000, 50));
    expect(s[0].ascent, greaterThan(400));
  });

  test('json round trip', () {
    final t = sampleTour()..waypoints[2].overnight = true;
    t.legs[1] = null;
    final back = Tour.fromJson(t.toJson());
    expect(back.waypoints.length, 4);
    expect(back.legs[1], isNull);
    expect(back.legs[0]!.points.length, 1001);
    expect(back.legs[0]!.elevations.length, 1001);
    expect(back.distance, closeTo(t.distance, 1));
    expect(back.stages.length, 2);
  });

  test('leg split and join are inverse', () {
    final leg = sampleTour().legs.first!;
    final (a, b) = leg.splitAt(400, 0.5);
    expect(a.distance + b.distance, closeTo(leg.distance, 0.01));
    final j = a.join(b);
    expect(j.points.length, leg.points.length + 1);
    expect(j.distance, closeTo(leg.distance, 0.01));
  });

  test('splitAt inserts an overnight waypoint', () {
    final t = sampleTour();
    final rev = t.revision;
    final wp = StagePlanner.splitAt(t, 150000)!;
    expect(wp.overnight, isTrue);
    expect(t.waypoints.length, 5);
    expect(t.legs.length, 4);
    expect(t.stages.length, 2);
    expect(t.stages.first.distance, closeTo(150000, 100));
    expect(t.distance, closeTo(300000, 100));
    expect(t.revision, greaterThan(rev));
  });

  test('splitAt near an existing waypoint marks it instead', () {
    final t = sampleTour();
    final wp = StagePlanner.splitAt(t, 100020)!;
    expect(wp.id, 'w1000');
    expect(t.waypoints.length, 4);
  });

  Leg line(LatLng a, LatLng b, {double ele = 400}) =>
      Leg(points: [a, lerpLatLng(a, b, 0.5), b], elevations: [ele, ele + 50, ele]);

  test('a stay leads the route to the place and can be removed again', () {
    final t = sampleTour();
    final track = RouteTrack.fromTour(t);
    final before = t.legs[1]!.points;
    const camp = LatLng(46.35, 8.02);
    final entry = track.pointAt(148000), exit = track.pointAt(152000);
    final wp = StagePlanner.insertStay(
        t, DetourPlan(148000, 152000, line(entry, camp), line(camp, exit)), camp,
        name: 'Camping', poiId: 'n1')!;
    expect(wp.overnight, isTrue);
    expect(t.stages.length, 2);
    expect(t.stages.first.end.position, camp);
    expect(t.legs[1]!.points.last, camp);
    expect(t.legs[1]!.hasElevation, isTrue);
    expect(t.distance, greaterThan(300000));

    final stored = Tour.fromJson(t.toJson());
    StagePlanner.removeWaypoint(stored, 2);
    expect(stored.legs.length, 3);
    expect(stored.distance, closeTo(300000, 150));
    expect(stored.legs[1]!.points.first.latitude, closeTo(before.first.latitude, 1e-5));
  });

  test('removing an on-route stop keeps the route, a via point reroutes', () {
    final t = sampleTour();
    StagePlanner.splitAt(t, 150000);
    StagePlanner.removeWaypoint(t, 2);
    expect(t.isComplete, isTrue);
    expect(t.distance, closeTo(300000, 100));
    StagePlanner.removeWaypoint(t, 1);
    expect(t.legs.first, isNull);
  });

  test('reroute keeps the way ridden and drops skipped via points', () {
    final t = sampleTour();
    final track = RouteTrack.fromTour(t);
    const here = LatLng(45.95, 8.05);
    StagePlanner.reroute(t,
        leave: 90000,
        rejoin: 110000,
        ridden: const [LatLng(45.85, 8.03), here],
        fresh: line(here, track.pointAt(110000)));
    expect(t.waypoints.map((w) => w.id), isNot(contains('w1000')));
    expect(t.waypoints.length, 4);
    expect(t.waypoints[1].position, here);
    expect(t.legs[0]!.source, LegSource.track);
    expect(t.legs[0]!.points.length, greaterThan(900));
    expect(t.legs[0]!.points, contains(const LatLng(45.85, 8.03)));
    expect(t.legs[1]!.points.last.latitude, closeTo(t.waypoints[2].position.latitude, 1e-6));
  });

  test('stops of version 1.0 files stay removable', () {
    final j = sampleTour().toJson();
    (j['waypoints'] as List)[1]['auto'] = true;
    expect(Tour.fromJson(j).waypoints[1].onRoute, isTrue);
  });

  group('GPX', () {
    test('write and read back, one track per day', () {
      final t = sampleTour()..waypoints[2].overnight = true;
      final xml = Gpx.write(t);
      final gpx = Gpx.parse(xml);
      expect(gpx.name, 'Sample');
      expect(gpx.tracks.length, 2);
      expect(gpx.waypoints.length, 2);
      final back = Gpx.toTour(gpx);
      expect(back.stages.length, 2);
      expect(back.distance, closeTo(t.distance, 100));
      expect(back.legs.every((l) => l!.source == LegSource.track), isTrue);
      // Straight input collapses to very few points after simplification.
      expect(back.legs.first!.points.length, lessThan(10));
      expect(back.legs.first!.hasElevation, isTrue);
    });

    test('parses GPX 1.0 routes without namespace prefix issues', () {
      const xml = '''<?xml version="1.0"?>
<gpx version="1.0" xmlns="http://www.topografix.com/GPX/1/0">
  <rte><name>R</name>
    <rtept lat="47.0" lon="8.0"/><rtept lat="47.1" lon="8.0"/><rtept lat="47.2" lon="8.1"/>
  </rte>
  <wpt lat="47.1" lon="8.0"><name>Water</name></wpt>
</gpx>''';
      final gpx = Gpx.parse(xml);
      expect(gpx.tracks.single.points.length, 3);
      expect(gpx.tracks.single.elevations, isEmpty);
      expect(gpx.waypoints.single.name, 'Water');
      final t = Gpx.toTour(gpx);
      expect(t.waypoints.length, 2);
      expect(t.stages.length, 1);
    });

    test('gaps between tracks become unrouted legs', () {
      const xml = '''<gpx xmlns="http://www.topografix.com/GPX/1/1">
<trk><name>Day 1</name><trkseg><trkpt lat="47.0" lon="8.0"/><trkpt lat="47.1" lon="8.0"/></trkseg></trk>
<trk><name>Day 2</name><trkseg><trkpt lat="47.2" lon="8.0"/><trkpt lat="47.3" lon="8.0"/></trkseg></trk>
</gpx>''';
      final t = Gpx.toTour(Gpx.parse(xml));
      expect(t.legs.length, 3);
      expect(t.legs[1], isNull);
      expect(t.waypoints[1].overnight, isTrue);
      expect(t.waypoints[1].name, 'Day 1');
    });
  });
}
