import 'package:latlong2/latlong.dart';

import 'http.dart';

/// Rough long-distance bicycle routes from an OSRM server. Only used to find
/// sensible cut points for legs that are too long for BRouter.
class RoughRouteService {
  final Http http;
  static const base = 'https://routing.openstreetmap.de/routed-bike';

  RoughRouteService(this.http);

  Future<List<LatLng>> route(LatLng from, LatLng to) async {
    String c(LatLng p) => '${p.longitude.toStringAsFixed(6)},${p.latitude.toStringAsFixed(6)}';
    final uri = Uri.parse('$base/route/v1/driving/${c(from)};${c(to)}')
        .replace(queryParameters: {'overview': 'full', 'geometries': 'geojson'});
    final json = await http.getJson(uri) as Map<String, dynamic>;
    final routes = json['routes'] as List? ?? const [];
    if (routes.isEmpty) {
      throw const ServiceException('No cycling route exists between these places.');
    }
    return [
      for (final c in routes.first['geometry']['coordinates'] as List)
        LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()),
    ];
  }
}
