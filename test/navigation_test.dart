import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velosm/core/geo.dart';
import 'package:velosm/core/route_track.dart';
import 'package:velosm/models/poi.dart';
import 'package:velosm/models/route_sign.dart';
import 'package:velosm/models/tour.dart';
import 'package:velosm/services/http.dart';
import 'package:velosm/services/storage.dart';
import 'package:velosm/state/app_state.dart';
import 'package:velosm/state/settings.dart';
import 'package:velosm/ui/screens/navigation_screen.dart';
import 'package:velosm/ui/screens/order_screen.dart';
import 'package:velosm/ui/screens/own_place_screen.dart';
import 'package:velosm/ui/screens/stay_planner_screen.dart';
import 'package:velosm/ui/screens/tour_screen.dart';
import 'package:velosm/ui/widgets/base_map.dart';
import 'package:velosm/ui/widgets/elevation_profile.dart';
import 'package:velosm/ui/widgets/place_finder.dart';
import 'package:velosm/ui/widgets/poi_widgets.dart';
import 'package:velosm/state/poi_manager.dart';
import 'package:velosm/state/tour_editor.dart';

import 'core_test.dart' show northLine;
import 'long_router_test.dart' show straight;

class FakeGps extends GeolocatorPlatform {
  final fixes = StreamController<Position>.broadcast();

  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async => LocationPermission.always;
  @override
  Future<Position?> getLastKnownPosition({bool forceLocationManager = false}) async => null;
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) => fixes.stream;

  void at(LatLng p, {double heading = 0, double speed = 5}) => fixes.add(Position(
        latitude: p.latitude,
        longitude: p.longitude,
        timestamp: DateTime.now(),
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: heading,
        headingAccuracy: 0,
        speed: speed,
        speedAccuracy: 0,
      ));
}

final line = northLine(const LatLng(45, 8), 401, 100); // 40 km

Tour tour() => Tour(
      id: 'nav',
      name: 'Nav',
      waypoints: [
        Waypoint(id: 'a', position: line.first),
        Waypoint(id: 'b', position: line[200], name: 'Village', overnight: true),
        Waypoint(id: 'c', position: line.last),
      ],
      legs: [
        Leg(points: line.sublist(0, 201), elevations: List.generate(201, (i) => i * 1.0), signs: const [
          SignRun(0, 12000, RouteSign(id: 1, name: 'Mittelland-Route', ref: '5', group: 'NAT')),
          SignRun(12000, 20000, RouteSign(id: 2, name: 'Seeweg', group: 'LOC')),
        ]),
        Leg(points: line.sublist(200), elevations: List.generate(201, (i) => 200.0), signs: const []),
      ],
    );

void main() {
  late FakeGps gps;
  late AppState app;
  late Directory dir;
  var down = false;

  setUp(() async {
    down = false;
    SharedPreferences.setMockInitialValues({'keepScreenOn': false});
    dir = Directory.systemTemp.createTempSync('velosm_nav');
    gps = FakeGps();
    GeolocatorPlatform.instance = gps;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    app = AppState(
      settings: await Settings.load(),
      repo: TourRepository(dir),
      http: Http(MockClient((r) async => r.url.path.endsWith('/brouter')
          ? (down ? http.Response('not mapped', 400) : straight(r.url))
          : http.Response('{"elements":[],"results":[]}', 200))),
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Widget wrap(Widget child) => MultiProvider(providers: [
        ChangeNotifierProvider.value(value: app.settings),
        ChangeNotifierProvider.value(value: app),
      ], child: MaterialApp(home: child));

  MapCamera camera(WidgetTester t) => MapCamera.of(t.element(find.byType(MarkerLayer).first));

  Future<void> ride(WidgetTester t, LatLng p, {double heading = 0}) async {
    gps.at(p, heading: heading);
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  /// Rider's position on screen relative to the map center.
  Offset puck(WidgetTester t, LatLng p) {
    final c = camera(t);
    return c.latLngToScreenOffset(p) - c.nonRotatedSize.center(Offset.zero);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pump(const Duration(seconds: 60));
  }

  testWidgets('map follows position and direction, dragging pauses it', (t) async {
    await t.pumpWidget(wrap(NavigationScreen(tour: tour())));
    await t.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 60; i += 10) {
      await ride(t, line[i], heading: 90);
      expect(puck(t, line[i]).dx.abs(), lessThan(2));
      expect(puck(t, line[i]).dy.abs(), lessThan(60));
    }
    expect((camera(t).rotation + 90) % 360, closeTo(0, 0.1)); // east is up

    await t.dragFrom(const Offset(300, 300), const Offset(-150, 0));
    await t.pump(const Duration(milliseconds: 600));
    final looking = camera(t).center;
    await ride(t, line[70], heading: 90);
    expect(haversine(camera(t).center, looking), lessThan(1));
    await t.pump(const Duration(seconds: 16));
    await ride(t, line[72], heading: 90);
    expect(puck(t, line[72]).distance, lessThan(60));

    await t.tap(find.byTooltip('Riding direction up'));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    expect(camera(t).rotation % 360, closeTo(0, 0.1));
    expect(app.settings.headingUp, isFalse);
    await close(t);
  });

  testWidgets('shows the signposted route followed and the next one', (t) async {
    await t.pumpWidget(wrap(NavigationScreen(tour: tour())));
    await t.pump(const Duration(milliseconds: 100));
    await ride(t, line[20]);
    expect(find.text('5 · Mittelland-Route'), findsOneWidget);
    expect(find.text('for 10.0 km, then'), findsOneWidget);
    expect(find.text('Seeweg'), findsOneWidget);
    await close(t);
  });

  testWidgets('elevation profile follows the rider', (t) async {
    t.view.physicalSize = const Size(1200, 3600);
    addTearDown(t.view.reset);
    await t.pumpWidget(wrap(NavigationScreen(tour: tour())));
    await t.pump(const Duration(milliseconds: 100));
    ElevationProfile chart() => t.widget<ElevationProfile>(find.byType(ElevationProfile));
    await ride(t, line[50]);
    await t.tap(find.byTooltip('Elevation profile'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('↑ 150 m left'), findsOneWidget);
    expect(chart().marker, closeTo(5000, 20));
    expect(chart().data.last.$1, closeTo(20000, 20));
    await ride(t, line[80]);
    expect(find.text('↑ 120 m left'), findsOneWidget);
    expect(chart().marker, closeTo(8000, 20));

    await t.tap(find.text('10 km'));
    await t.pump();
    expect(find.textContaining(RegExp(r'↑ (99|10[0-2]) m left')), findsOneWidget);
    expect(chart().data.first.$1, closeTo(7000, 20));
    expect(chart().data.last.$1, closeTo(18000, 20));
    await t.tap(find.widgetWithText(ChoiceChip, 'Tour'));
    await t.pump();
    expect(chart().data.last.$1, closeTo(40000, 50));
    expect(app.settings.profileRange, ProfileRange.tour);
    await close(t);
  });

  testWidgets('leaving the route changes nothing until rerouting', (t) async {
    final trip = tour();
    await t.pumpWidget(wrap(NavigationScreen(tour: trip)));
    await t.pump(const Duration(milliseconds: 100));
    await ride(t, line[50]);
    final revision = trip.revision, before = trip.distance;
    final off = [for (var i = 1; i <= 5; i++) LatLng(line[50 + i * 2].latitude, 8 + i * 0.003)];
    for (final p in off) {
      await ride(t, p, heading: 45);
    }
    expect(find.text('Off route'), findsOneWidget);
    expect(trip.revision, revision);
    expect(find.text('15.0 km · ↑ 150 m'), findsOneWidget); // progress to tonight's stop is kept

    await t.tap(find.text('Reroute'));
    await t.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5));
    await t.tap(find.text('Back to the planned route'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Off route'), findsNothing);
    expect(trip.waypoints.length, 4);
    expect(trip.distance, greaterThan(before));
    expect(RouteTrack.fromLegs([trip.legs.first!]).nearest(off[2])!.offset, lessThan(10));
    expect(trip.stages.length, 2);
    await close(t);
  });

  Poi shop(String id, int at) => Poi(id: id, position: line[at], category: 'supermarket',
      tags: {'shop': 'supermarket', 'name': 'Shop $id'});

  testWidgets('day stops end at tonight\'s place, which is always shown', (t) async {
    t.view.physicalSize = const Size(1200, 3600);
    addTearDown(t.view.reset);
    app.settings.lookFor = 'supermarket';
    final trip = tour();
    final editor = TourEditor(app, trip);
    final pois = PoiManager(app, trip)..loaded = true;
    pois.cache.addAll([shop('n1', 50), shop('n2', 180), shop('n3', 260)]);
    await t.pumpWidget(wrap(NavigationScreen(tour: trip, editor: editor, pois: pois)));
    await t.pump(const Duration(milliseconds: 100));
    await ride(t, line[20]);
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Tonight: Village'), findsOneWidget);
    expect(find.text('18.0 km · ↑ 180 m'), findsOneWidget);
    expect(find.text('Last one before Village'), findsOneWidget);
    expect(find.text('Shop n1'), findsOneWidget);
    expect(find.text('Shop n2'), findsNWidgets(2)); // in the list and as the last one
    expect(find.text('Shop n3'), findsNothing);

    // At the night's place, the next day's stops show up.
    await ride(t, line[199]);
    expect(find.text('You are here'), findsOneWidget);
    expect(find.text('Shop n3'), findsOneWidget);
    await ride(t, line[210]);
    expect(find.text('Tonight: not planned'), findsOneWidget);
    expect(find.text('19.0 km to the finish'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    editor.dispose();
    pois.dispose();
    await close(t);
  });

  test('only shelters are both day stop and place to sleep', () {
    final both = PoiCategory.all.where((c) => c.isSleep && c.isDayStop);
    expect(both.map((c) => c.id), ['shelter']);
    expect(PoiCategory.dayStops.map((c) => c.id), isNot(contains('camping')));
    app.settings.lookFor = 'camping'; // chosen in an earlier version
    expect(app.settings.lookFor, isNull);
  });

  test('a night moves to another place, also from a detour', () async {
    final trip = tour()..waypoints.removeAt(1);
    trip.legs
      ..clear()
      ..add(Leg(points: line, elevations: List.filled(401, 0.0), signs: const []));
    final editor = TourEditor(app, trip);
    PoiOnRoute camp(String id, int at, double lon) {
      final poi = Poi(id: id, position: LatLng(line[at].latitude, lon), category: 'camping',
          tags: {'tourism': 'camp_site', 'name': id});
      return editor.track.placePois([poi]).first;
    }

    final before = trip.distance;
    await editor.sleepAt(camp('n1', 150, 8.02));
    expect(trip.distance, greaterThan(before + 500));
    final id = trip.waypoints[1].id;
    await editor.replaceNight(id, camp('n2', 250, 8));
    expect(trip.waypoints.length, 3);
    expect(trip.waypoints[1].name, 'n2');
    expect(trip.stages.first.distance, closeTo(25000, 60));
    expect(trip.distance, closeTo(before, 60)); // the detour to n1 is gone

    // Too far away: the night stays.
    final far = PoiOnRoute(Poi(id: 'n3', position: const LatLng(47, 12), category: 'camping',
        tags: const {'tourism': 'camp_site', 'name': 'n3'}), 100, 9000);
    await expectLater(editor.replaceNight(trip.waypoints[1].id, far), throwsException);
    expect(trip.waypoints[1].name, 'n2');
    expect(trip.stages.length, 2);
    editor.dispose();
  });

  test('own places become nights, even without a way there', () async {
    final trip = tour()..waypoints[1].overnight = false;
    final editor = TourEditor(app, trip);
    PoiOnRoute own(int at, double lon, String kind, {String name = ''}) {
      final p = LatLng(line[at].latitude, lon);
      final m = editor.track.nearest(p)!;
      return PoiOnRoute(Poi.own(p, kind, name: name), m.along, m.offset);
    }

    expect(await editor.sleepAt(own(100, 8.01, 'private', name: 'Anna')), isTrue);
    down = true;
    expect(await editor.sleepAt(own(300, 8.01, 'wild')), isFalse);
    final nights = trip.waypoints.where((w) => w.overnight).toList();
    expect(nights.map((w) => w.name), ['Anna', 'Wild camping']);
    expect(nights.map((w) => w.category), ['private', 'wild']);
    expect(nights.last.position.longitude, 8.01);
    final i = trip.waypoints.indexOf(nights.last);
    expect(trip.legs[i - 1]!.points.last.longitude, 8.01);
    expect(trip.legs[i - 1]!.hasElevation, isTrue);
    final length = trip.distance;
    editor.toggleOvernight(i);
    expect(trip.distance, lessThan(length - 1000));

    down = false;
    editor.moveWaypoint(1, LatLng(line[110].latitude, 8.01));
    expect(trip.waypoints[1].category, 'private');
    await editor.routeMissing();
    editor.dispose();
  });

  test('changing the order keeps unchanged ways and chosen nights', () async {
    final trip = Tour(id: 'o', name: 'O', cycleRoutes: CycleRoutes.any, waypoints: [
      for (final (i, id) in ['a', 'b', 'c', 'd', 'e'].indexed)
        Waypoint(id: id, position: line[i * 100], name: id),
    ], legs: [
      for (var i = 0; i < 4; i++) Leg(points: line.sublist(i * 100, i * 100 + 101)),
    ]);
    final editor = TourEditor(app, trip);
    editor.endDayAt(5000); // between a and b, stays
    editor.endDayAt(25000); // between c and d, goes
    final camp = Poi(id: 'n1', position: line[350], category: 'camping',
        tags: const {'tourism': 'camp_site', 'name': 'Camp'});
    await editor.sleepAt(PoiOnRoute(camp, 35000, 0));
    final ids = [for (final w in trip.waypoints) w.id];
    expect(ids.length, 8); // a, night, b, c, night, d, camp, e
    final ab = trip.legs[0];

    final lost = editor.setOrder([ids[0], ids[1], ids[2], 'd', ids[4], 'c', ids[6], 'e']);
    expect(lost, 1);
    expect([for (final w in trip.waypoints) w.name], ['a', null, 'b', 'd', 'c', 'Camp', 'e']);
    expect(trip.legs[0], same(ab));
    expect(trip.legs[5], isNotNull); // camp to e
    expect(trip.legs.sublist(2, 5), everyElement(isNull));
    await editor.routeMissing();
    expect(trip.isComplete, isTrue);
    expect(haversine(trip.legs[2]!.points.last, line[300]), lessThan(1));

    editor.toggleOvernight(5); // the camp goes completely, not just its night
    expect(trip.waypoints.length, 6);
    editor.setOrder([ids[1], 'a', 'e']); // nights can't start a tour
    expect(trip.stages.length, 1);
    await editor.routeMissing();
    editor.dispose();
  });

  testWidgets('places are dragged into another order', (t) async {
    t.view.physicalSize = const Size(1200, 3600);
    addTearDown(t.view.reset);
    List<String>? result;
    final trip = tour()..waypoints.last.name = 'Goal';
    await t.pumpWidget(wrap(Builder(
        builder: (c) => TextButton(
            onPressed: () async => result = await Navigator.push<List<String>>(
                c, MaterialPageRoute(builder: (_) => OrderScreen(tour: trip))),
            child: const Text('go')))));
    await t.tap(find.text('go'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final handle = await t.startGesture(t.getCenter(find.byIcon(Icons.drag_handle).last));
    await t.pump(const Duration(milliseconds: 200));
    for (var i = 0; i < 10; i++) {
      await handle.moveBy(const Offset(0, -11));
      await t.pump(const Duration(milliseconds: 50));
    }
    await handle.up();
    await t.pumpAndSettle();
    expect(trip.waypoints.last.name, 'Goal'); // untouched until confirmed
    await t.tap(find.text('Recalculate'));
    await t.pump(const Duration(seconds: 1));
    expect(result, ['a', 'c', 'b']);
    await close(t);
  });

  testWidgets('day stops disappear from the map when nothing is looked for', (t) async {
    t.view.physicalSize = const Size(1200, 3600);
    addTearDown(t.view.reset);
    app.settings.lookFor = 'atm';
    await t.pumpWidget(wrap(TourScreen(tour: tour())));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(LookForChip), findsOneWidget);
    await t.tap(find.text('Day stops'));
    await t.pump(const Duration(milliseconds: 300));
    await t.ensureVisible(find.byType(DropdownButtonFormField<String?>));
    await t.tap(find.byType(DropdownButtonFormField<String?>));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('Nothing').last);
    await t.pump(const Duration(seconds: 1));
    expect(app.settings.lookFor, isNull);
    expect(find.byTooltip('Hide'), findsNothing);
    app.settings.lookFor = 'atm';
    await t.pump();
    await t.tap(find.descendant(
        of: find.byType(LookForChip), matching: find.byTooltip('Hide')));
    await t.pump();
    expect(app.settings.lookFor, isNull);
    await close(t);
  });

  testWidgets('day stops are hidden while navigating', (t) async {
    t.view.physicalSize = const Size(1080, 2200);
    t.view.devicePixelRatio = 2.6;
    addTearDown(t.view.reset);
    app.settings.lookFor = 'atm';
    final trip = tour();
    final editor = TourEditor(app, trip);
    final pois = PoiManager(app, trip)..loaded = true;
    pois.cache.addAll([
      Poi(id: 'n1', position: line[30], category: 'atm',
          tags: const {'amenity': 'atm', 'name': 'Cash'}),
    ]);
    await t.pumpWidget(wrap(NavigationScreen(tour: trip, editor: editor, pois: pois)));
    await t.pump(const Duration(milliseconds: 100));
    await ride(t, line[20]);
    final markers = find.descendant(of: find.byType(MarkerLayer), matching: find.byType(PoiBadge));

    for (final where in [find.byType(LookForField), find.byType(LookForChip)]) {
      app.settings.lookFor = 'atm';
      await ride(t, line[21]);
      expect(markers, findsOneWidget);
      final clear = find.descendant(of: where, matching: find.byTooltip('Hide'));
      await t.ensureVisible(clear);
      await t.pump();
      await t.tap(clear);
      await t.pump();
      expect(app.settings.lookFor, isNull);
      expect(markers, findsNothing); // without waiting for the next position
      expect(find.byTooltip('Hide'), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
    editor.dispose();
    pois.dispose();
    await close(t);
  });

  testWidgets('a night is put on the map', (t) async {
    t.view.physicalSize = const Size(1200, 3000);
    addTearDown(t.view.reset);
    final editor = TourEditor(app, tour());
    PoiOnRoute? result;
    await t.pumpWidget(wrap(Builder(
        builder: (c) => TextButton(
            onPressed: () async => result = await Navigator.push<PoiOnRoute>(
                c, MaterialPageRoute(builder: (_) => OwnPlaceScreen(editor: editor, dayStart: 0))),
            child: const Text('go')))));
    await t.tap(find.text('go'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Tap the map where you want to sleep.'), findsOneWidget);
    await t.tap(find.text('Sleep here'), warnIfMissed: false);
    expect(result, isNull);

    await t.tapAt(t.getCenter(find.byType(BaseMap)) + const Offset(3, 60));
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('off the route'), findsOneWidget);
    await t.tap(find.text('Wild camping'));
    await t.enterText(find.byType(TextField), 'By the lake');
    await t.pump();
    await t.tap(find.text('Sleep here'));
    await t.pump(const Duration(seconds: 1));
    expect(result!.poi.category, 'wild');
    expect(result!.poi.name, 'By the lake');
    expect(result!.along, inExclusiveRange(1000, 20000));
    await t.pumpWidget(const SizedBox());
    editor.dispose();
    await close(t);
  });

  testWidgets('an empty night separates the days and offers to choose a place', (t) async {
    t.view.physicalSize = const Size(1200, 3600);
    addTearDown(t.view.reset);
    final trip = tour()..waypoints[1].name = null;
    await t.pumpWidget(wrap(TourScreen(tour: trip)));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('No place chosen'), findsOneWidget);
    expect(find.text('Night 1'), findsOneWidget);
    await t.tap(find.text('Choose a place'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Place for night 1'), findsOneWidget);
    expect(find.text('Campsites after 0–40 km'), findsOneWidget); // around km 20
    await close(t);
  });

  testWidgets('nights are planned one after the other', (t) async {
    t.view.physicalSize = const Size(1200, 3600);
    addTearDown(t.view.reset);
    final trip = tour()..waypoints[1].overnight = false;
    final editor = TourEditor(app, trip);
    final pois = PoiManager(app, trip)..loaded = true;
    pois.cache.addAll([
      Poi(id: 'n1', position: line[150], category: 'camping',
          tags: const {'tourism': 'camp_site', 'name': 'Camp One'}),
      Poi(id: 'n2', position: LatLng(line[300].latitude, 8.01), category: 'camping',
          tags: const {'tourism': 'camp_site', 'name': 'Camp Two'}),
    ]);
    await t.pumpWidget(wrap(StayPlannerScreen(editor: editor, pois: pois, here: 5000)));
    await t.pump(const Duration(milliseconds: 500));
    await t.drag(find.byType(RangeSlider), const Offset(-1, 0));
    final slider = t.widget<RangeSlider>(find.byType(RangeSlider));
    slider.onChanged!(const RangeValues(0, 60));
    slider.onChangeEnd!(const RangeValues(0, 60));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('10.0 km · ↑ 102 m'), findsOneWidget);
    expect(find.text('25.0 km · ↑ 150 m'), findsOneWidget);

    await t.tap(find.byTooltip('Sleep here').first);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    // Distances count from the first night, and from the rider as well.
    expect(find.text('15.0 km · ↑ 48 m'), findsOneWidget);
    expect(find.text('From here: 25.0 km · ↑ 150 m'), findsOneWidget);

    await t.tap(find.byTooltip('Sleep here').last);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    final nights = trip.waypoints.where((w) => w.overnight).toList();
    expect(nights.map((w) => w.name), ['Camp One', 'Camp Two']);
    expect(trip.legs[trip.waypoints.indexOf(nights.last) - 1]!.points.last.longitude, closeTo(8.01, 1e-6));
    await t.pumpWidget(const SizedBox());
    editor.dispose();
    pois.dispose();
    await close(t);
  });
}
