import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';

import '../models/tour.dart';
import 'http.dart';

/// Routing profile offered in the UI (all exist on the public brouter.de).
class RoutingProfile {
  final String id;
  final String label;
  final String description;

  const RoutingProfile(this.id, this.label, this.description);

  static const all = [
    RoutingProfile('trekking', 'Touring',
        'Loaded touring bike. Prefers signposted cycle routes and quiet roads.'),
    RoutingProfile('safety', 'Safety first', 'Avoids traffic as much as possible.'),
    RoutingProfile('fastbike-lowtraffic', 'Road bike, low traffic',
        'Paved roads only, avoids busy roads.'),
    RoutingProfile('fastbike', 'Road bike', 'Fast, paved roads.'),
    RoutingProfile('gravel', 'Gravel', 'Allows unpaved tracks.'),
    RoutingProfile('shortest', 'Shortest', 'Shortest path, ignores comfort.'),
  ];

  static RoutingProfile byId(String id) =>
      all.firstWhere((p) => p.id == id, orElse: () => all.first);
}

/// Client for a BRouter server (https://brouter.de or self-hosted).
class BRouterService {
  final Http http;
  final String baseUrl;
  final Future<String> Function() _longRoutesProfile;

  /// Ids of the uploaded profile by server.
  static final Map<String, String> _uploaded = {};

  BRouterService(this.http, this.baseUrl, {Future<String> Function()? longRoutesProfile})
      : _longRoutesProfile = longRoutesProfile ??
            (() => rootBundle.loadString('assets/profiles/long-routes.brf'));

  String get _base =>
      baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;

  /// Id of the profile that prefers long cycle routes, or null if the server
  /// doesn't take uploads.
  Future<String?> _uploadLongRoutes() async {
    final known = _uploaded[baseUrl];
    if (known != null) return known;
    try {
      final json = jsonDecode(await http.postText(
          Uri.parse('$_base/brouter/profile'), await _longRoutesProfile())) as Map<String, dynamic>;
      final id = json['profileid'];
      if (id is! String || json['error'] != null) return null;
      return _uploaded[baseUrl] = id;
    } on ServiceException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Uri buildUri(List<LatLng> points, String profile,
      {bool stickToCycleRoutes = false, bool approximate = false}) {
    final lonlats = points
        .map((p) => '${p.longitude.toStringAsFixed(6)},${p.latitude.toStringAsFixed(6)}')
        .join('|');
    final params = {
      'lonlats': lonlats,
      'profile': profile,
      'alternativeidx': '0',
      'format': 'geojson',
      'timode': '3',
      // Parameter of the trekking profile: strongly favor ways that are part
      // of signposted cycle route relations (lcn/rcn/ncn/icn).
      if (stickToCycleRoutes && profile.startsWith('trekking'))
        'profile:stick_to_cycleroutes': '1',
      // Skips the exact second pass: far less work, almost the same route.
      if (approximate) 'profile:pass2coefficient': '-1',
    };
    return Uri.parse('$_base/brouter').replace(queryParameters: params);
  }

  Future<Leg> route(LatLng from, LatLng to,
      {required String profile,
      CycleRoutes cycleRoutes = CycleRoutes.off,
      bool approximate = false}) async {
    final long = cycleRoutes == CycleRoutes.long && profile == 'trekking'
        ? await _uploadLongRoutes()
        : null;
    final uri = buildUri([from, to], long ?? profile,
        stickToCycleRoutes: cycleRoutes != CycleRoutes.off, approximate: approximate);
    final String body;
    try {
      body = await http.get(uri, timeout: const Duration(seconds: 60));
    } on HttpStatusException catch (e) {
      // Servers drop uploaded profiles now and then: the next try uploads it again.
      if (long != null && e.status >= 500) _uploaded.remove(baseUrl);
      if (e.status == 429 || e.status >= 500) throw ServerBusyException(e.message);
      throw _explain(e.message);
    }
    return parse(body);
  }

  static ServiceException _explain(String msg) {
    if (msg.contains('not mapped') || msg.contains('position not')) {
      return const ServiceException(
          'A waypoint is too far from any road or path. Move it closer to a road.');
    }
    if (msg.contains('watchdog') || msg.contains('timeout')) {
      return const ServerBusyException('The routing server is overloaded at the moment.');
    }
    return ServiceException(msg);
  }

  /// Parses a BRouter GeoJSON answer into a leg.
  static Leg parse(String body) {
    final trimmed = body.trimLeft();
    if (!trimmed.startsWith('{')) {
      throw _explain(trimmed.split('\n').first);
    }
    final json = jsonDecode(trimmed) as Map<String, dynamic>;
    final features = json['features'] as List? ?? const [];
    if (features.isEmpty) throw const ServiceException('Routing returned no route.');
    final f = features.first as Map<String, dynamic>;
    final coords = (f['geometry'] as Map<String, dynamic>)['coordinates'] as List;
    final pts = <LatLng>[];
    final ele = <double>[];
    var hasEle = true;
    for (final c in coords) {
      final l = c as List;
      pts.add(LatLng((l[1] as num).toDouble(), (l[0] as num).toDouble()));
      if (l.length > 2 && l[2] != null) {
        ele.add((l[2] as num).toDouble());
      } else {
        hasEle = false;
      }
    }
    final props = f['properties'] as Map<String, dynamic>? ?? const {};
    final hints = <TurnHint>[
      for (final h in (props['voicehints'] as List? ?? const []))
        if (h is List && h.length >= 2)
          TurnHint((h[0] as num).toInt(), (h[1] as num).toInt(),
              h.length > 2 ? (h[2] as num).toInt() : 0),
    ];
    return Leg(
      points: pts,
      elevations: hasEle && ele.length == pts.length ? ele : const [],
      source: LegSource.routed,
      hints: hints,
    );
  }
}

/// Text for a BRouter voice hint command.
String turnText(int command, int exit) {
  switch (command) {
    case 1:
      return 'Continue straight';
    case 2:
      return 'Turn left';
    case 3:
      return 'Turn slightly left';
    case 4:
      return 'Turn sharply left';
    case 5:
      return 'Turn right';
    case 6:
      return 'Turn slightly right';
    case 7:
      return 'Turn sharply right';
    case 8:
      return 'Keep left';
    case 9:
      return 'Keep right';
    case 10:
    case 11:
    case 12:
      return 'Make a U-turn';
    case 13:
      return 'Off route';
    case 14:
    case 15:
      return exit > 0 ? 'Roundabout: take exit $exit' : 'Enter the roundabout';
    case 16:
      return 'Straight line section';
    case 17:
      return 'Take the exit on the left';
    case 18:
      return 'Take the exit on the right';
    default:
      return 'Continue';
  }
}
