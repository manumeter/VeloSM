import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../core/geo.dart';
import '../core/sign_matching.dart';
import '../models/route_sign.dart';
import '../models/tour.dart';
import 'http.dart';
import 'waymarked_service.dart';

/// Finds out which signposted routes a leg follows, using the route
/// geometries of Waymarked Trails.
class SignService {
  final Http http;

  static const double chunk = 15000;
  static const double _step = 40;

  SignService(this.http);

  Future<List<SignRun>> lookUp(Leg leg, {bool Function()? isCancelled}) async {
    final samples = sampleLine(leg.points, _step);
    final perChunk = (chunk / _step).round();
    final parts = <List<SignRun>>[];
    for (var i = 0; i < samples.length; i += perChunk) {
      if (isCancelled?.call() ?? false) break;
      // One sample of overlap keeps runs connected across chunks.
      final part = samples.sublist(i, math.min(samples.length, i + perChunk + 1));
      final box = GeoBounds.of([for (final s in part) s.$2]).expanded(50);
      final (x0, y0) = toWebMercator(LatLng(box.south, box.west));
      final (x1, y1) = toWebMercator(LatLng(box.north, box.east));
      final bbox = [x0, y0, x1, y1].map((v) => v.round()).join(',');
      final list = await http.get(Uri.parse('${WaymarkedService.base}/list/by_area')
          .replace(queryParameters: {'bbox': bbox, 'limit': '100'}));
      final signs = parseSigns(list);
      if (signs.isEmpty) continue;
      final segments = await http.get(Uri.parse('${WaymarkedService.base}/list/segments').replace(
          queryParameters: {'bbox': bbox, 'relations': signs.map((s) => s.id).join(',')}));
      parts.add(await compute(_match, (part, signs, segments)));
    }
    return joinRuns(parts.expand((p) => p));
  }

  /// Named routes only: a sign needs something to show.
  static List<RouteSign> parseSigns(String body) {
    final json = jsonDecode(body) as Map<String, dynamic>;
    String? text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    return [
      for (final r in json['results'] as List? ?? const [])
        if (r['type'] == 'relation' && (text(r['name']) ?? text(r['ref'])) != null)
          RouteSign(
            id: (r['id'] as num).toInt(),
            name: text(r['name']),
            ref: text(r['ref']),
            group: text(r['group']),
            symbol: r['symbol_id'] == 'None' ? null : text(r['symbol_id']),
          ),
    ];
  }

  static List<SignRun> _match((List<(double, LatLng)>, List<RouteSign>, String) args) {
    final (samples, signs, body) = args;
    final lines = <int, List<List<LatLng>>>{};
    for (final f in (jsonDecode(body) as Map<String, dynamic>)['features'] as List? ?? const []) {
      final id = (f['id'] ?? f['properties']?['id']) as num?;
      final geometry = f['geometry'] as Map<String, dynamic>?;
      if (id == null || geometry == null) continue;
      final coordinates = geometry['coordinates'] as List;
      final multi = geometry['type'] == 'MultiLineString' ? coordinates : [coordinates];
      (lines[id.toInt()] ??= []).addAll([
        for (final l in multi)
          [
            for (final c in l as List)
              fromWebMercator((c[0] as num).toDouble(), (c[1] as num).toDouble()),
          ],
      ]);
    }
    return [
      for (final s in signs)
        if (lines[s.id] != null) ...matchRuns(samples, lines[s.id]!, s, minLength: 80),
    ];
  }

  /// Reconnects runs of the same route that were cut at chunk borders.
  static List<SignRun> joinRuns(Iterable<SignRun> runs) {
    final open = <RouteSign, SignRun>{};
    final out = <SignRun>[];
    for (final r in [...runs]..sort((a, b) => a.from.compareTo(b.from))) {
      final last = open[r.sign];
      if (last != null && r.from - last.to <= 300) {
        open[r.sign] = SignRun(last.from, math.max(last.to, r.to), r.sign);
      } else {
        if (last != null) out.add(last);
        open[r.sign] = r;
      }
    }
    out.addAll(open.values);
    return out..sort((a, b) => a.from.compareTo(b.from));
  }
}
