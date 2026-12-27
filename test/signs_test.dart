import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:velosm/core/route_sections.dart';
import 'package:velosm/core/sign_matching.dart';
import 'package:velosm/models/route_sign.dart';
import 'package:velosm/models/tour.dart';
import 'package:velosm/services/sign_service.dart';

import 'core_test.dart' show northLine;

const ev6 = RouteSign(id: 1, name: 'EuroVelo 6', ref: 'EV6', group: 'INT', symbol: 'x');
const n5 = RouteSign(id: 2, name: 'Mittelland-Route', ref: '5', group: 'NAT');
const loc = RouteSign(id: 3, name: 'Seeweg', group: 'LOC');

Tour tourWith(List<List<SignRun>?> legs) {
  final line = northLine(const LatLng(45, 8), legs.length * 100 + 1, 100);
  return Tour(
    id: 't',
    name: 'T',
    waypoints: [for (var i = 0; i <= legs.length; i++) Waypoint(id: '$i', position: line[i * 100])],
    legs: [
      for (var i = 0; i < legs.length; i++)
        Leg(points: line.sublist(i * 100, i * 100 + 101), signs: legs[i]),
    ],
  );
}

String show(Tour t) => [
      for (final s in buildSections(t))
        '${(s.from / 1000).toStringAsFixed(1)}-${(s.to / 1000).toStringAsFixed(1)} '
            '${s.known ? s.sign?.badge ?? '-' : '?'}',
    ].join(', ');

void main() {
  test('sections cover signed, unsigned and unknown stretches', () {
    expect(
        show(tourWith([
          [const SignRun(2000, 10000, n5)],
          [const SignRun(0, 4000, n5)],
          null,
        ])),
        '0.0-2.0 -, 2.0-14.0 5, 14.0-20.0 -, 20.0-30.0 ?');
  });

  test('switches routes as rarely as possible, important ones win', () {
    expect(
        show(tourWith([
          [const SignRun(0, 9000, ev6), const SignRun(0, 9500, loc), const SignRun(8000, 10000, n5)],
        ])),
        '0.0-9.0 EV6, 9.0-10.0 5');
  });

  test('short crossings and gaps are ignored', () {
    expect(
        show(tourWith([
          [const SignRun(1000, 1200, loc), const SignRun(3000, 6000, n5), const SignRun(6400, 10000, n5)],
        ])),
        '0.0-3.0 -, 3.0-10.0 5');
  });

  test('leg split, join and json keep the signs', () {
    final leg = tourWith([
      [const SignRun(2000, 8000, n5)],
    ]).legs.first!;
    final (a, b) = leg.splitAtDistance(5000);
    expect(a.signs!.single.to, closeTo(5000, 1));
    expect(b.signs!.single.from, 0);
    expect(b.signs!.single.to, closeTo(3000, 1));
    final j = Leg.fromJson(a.join(b).toJson());
    expect(j.signs!.length, 2);
    expect(j.signs!.last.to, closeTo(8000, 2));
    expect(j.signs!.first.sign.ref, '5');
  });

  test('matching finds parallel stretches, not crossings', () {
    final line = northLine(const LatLng(45, 8), 101, 100);
    final samples = sampleLine(line, 40);
    // 10 m east of the line from km 2 to 7, plus a road crossing at km 9.
    final beside = [for (final p in line.sublist(20, 71)) LatLng(p.latitude, p.longitude + 0.00012)];
    final cross = [LatLng(line[90].latitude, 7.99), LatLng(line[90].latitude, 8.01)];
    final runs = matchRuns(samples, [beside, cross], n5);
    expect(runs.length, 1);
    expect(runs.single.from, closeTo(2000, 60));
    expect(runs.single.to, closeTo(7000, 60));
  });

  test('runs are reconnected at chunk borders, unnamed routes skipped', () {
    final runs = SignService.joinRuns(
        const [SignRun(0, 15000, n5), SignRun(15000, 20000, n5), SignRun(15000, 16000, loc)]);
    expect(runs.length, 2);
    expect(runs.firstWhere((r) => r.sign == n5).to, 20000);
    final signs = SignService.parseSigns('{"results":['
        '{"type":"relation","id":1,"name":null,"ref":null,"group":"LOC","symbol_id":"None"},'
        '{"type":"relation","id":2,"name":"A","group":"LOC","symbol_id":"None"}]}');
    expect(signs.single.id, 2);
    expect(signs.single.symbol, isNull);
  });
}
