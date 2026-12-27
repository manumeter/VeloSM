import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:velosm/core/geo.dart';
import 'package:velosm/models/tour.dart';
import 'package:velosm/services/brouter_service.dart';
import 'package:velosm/services/http.dart';
import 'package:velosm/services/long_router.dart';

import 'core_test.dart' show northLine;

http.Response straight(Uri u) {
  final pts = [
    for (final p in u.queryParameters['lonlats']!.split('|'))
      [for (final v in p.split(',')) double.parse(v), 400.0],
  ];
  return http.Response(
      jsonEncode({
        'features': [
          {
            'geometry': {'coordinates': pts},
            'properties': {'voicehints': []},
          }
        ]
      }),
      200);
}

final busy = http.Response('operation killed by thread-priority-watchdog after 1 seconds', 400);

double span(Uri u) {
  final p = [
    for (final s in u.queryParameters['lonlats']!.split('|'))
      LatLng(double.parse(s.split(',')[1]), double.parse(s.split(',')[0])),
  ];
  return haversine(p.first, p.last);
}

void main() {
  const from = LatLng(45, 8);
  final far = northLine(from, 6001, 100); // 600 km

  LongRouter router(http.Response Function(Uri) answer, List<Uri> calls) => LongRouter(
        BRouterService(
            Http(MockClient((r) async {
              calls.add(r.url);
              return answer(r.url);
            })),
            'https://b.example'),
        (_, _) async => far,
        retryDelay: Duration.zero,
      );

  test('short legs use one exact request', () async {
    final calls = <Uri>[];
    final leg = await router(straight, calls).route(from, far[300], profile: 'trekking');
    expect(leg.distance, closeTo(30000, 50));
    expect(calls.single.queryParameters, isNot(contains('profile:pass2coefficient')));
  });

  test('an overloaded server is asked again for an approximate route', () async {
    final calls = <Uri>[];
    final r = router((u) => calls.length < 2 ? busy : straight(u), calls);
    await r.route(from, far[300], profile: 'trekking');
    expect(calls.length, 2);
    expect(calls.last.queryParameters['profile:pass2coefficient'], '-1');
  });

  test('very long legs are routed in pieces, halving what still fails', () async {
    final calls = <Uri>[];
    final progress = <double>[];
    final leg = await router((u) => span(u) > 30000 ? busy : straight(u), calls)
        .route(from, far.last, profile: 'trekking', onProgress: progress.add);
    expect(leg.distance, closeTo(600000, 200));
    expect(leg.points.first.latitude, closeTo(45, 1e-6));
    expect(leg.points.last.latitude, closeTo(far.last.latitude, 1e-6));
    expect(progress.last, 1);
  });

  test('retrying continues with the pieces already routed', () async {
    final calls = <Uri>[];
    var down = false;
    final r = router((u) => down ? busy : straight(u), calls);
    down = false;
    var n = 0;
    final flaky = router((u) => ++n > 5 && down ? busy : straight(u), calls);
    down = true;
    await expectLater(flaky.route(from, far.last, profile: 'trekking'),
        throwsA(isA<ServiceException>().having((e) => e.message, 'message', contains('overloaded'))));
    down = false;
    calls.clear();
    await flaky.route(from, far.last, profile: 'trekking');
    expect(calls.length, 14 - 5);
    expect(r, isNotNull);
  });

  test('other errors are not retried', () async {
    final calls = <Uri>[];
    final r = router((_) => http.Response('from-position not mapped in existing datafile', 400), calls);
    await expectLater(r.route(from, far[300], profile: 'trekking'), throwsA(isA<ServiceException>()));
    expect(calls.length, 1);
  });

  test('spurs at cut points are removed', () {
    final main = northLine(from, 201, 100);
    final spur = [for (var i = 0; i <= 10; i++) LatLng(main[100].latitude, 8 + i * 0.001)];
    final joined = LongRouter.joinPieces([
      Leg(points: [...main.sublist(0, 101), ...spur.skip(1)]),
      Leg(points: [...spur.reversed, ...main.sublist(101)]),
    ]);
    expect(joined.distance, closeTo(20000, 30));
  });
}
