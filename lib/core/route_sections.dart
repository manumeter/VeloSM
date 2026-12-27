import 'dart:math' as math;

import '../models/route_sign.dart';
import '../models/tour.dart';
import 'geo.dart';

/// A stretch of the tour following one signposted route, or none.
class RouteSection {
  final double from;
  final double to;
  final RouteSign? sign;

  /// False where signposted routes have not been looked up yet.
  final bool known;

  const RouteSection(this.from, this.to, this.sign, {this.known = true});

  double get length => to - from;
}

/// Interruptions of a route shorter than this are ignored.
const double _bridge = 500;

/// Shorter stretches on a signposted route (e.g. crossings) are ignored.
const double _minSigned = 300;

/// Extra reach granted to more important routes, so that the tour doesn't
/// switch to a local route that merely lasts a little longer.
double _bonus(RouteSign s) => switch (s.group) {
      'INT' => 6000,
      'NAT' => 4000,
      'REG' => 2000,
      _ => 0,
    };

/// Divides the tour into sections with as few route changes as possible.
List<RouteSection> buildSections(Tour tour) {
  final runs = <RouteSign, List<(double, double)>>{};
  final unknown = <(double, double)>[];
  var offset = 0.0;
  for (var i = 0; i < tour.legs.length; i++) {
    final leg = tour.legs[i];
    final len = leg?.distance ??
        haversine(tour.waypoints[i].position, tour.waypoints[i + 1].position);
    if (leg?.signs == null) {
      unknown.add((offset, offset + len));
    } else {
      for (final r in leg!.signs!) {
        (runs[r.sign] ??= []).add((offset + r.from, offset + math.min(r.to, len)));
      }
    }
    offset += len;
  }
  final end = offset;
  final merged = <(double, double, RouteSign)>[];
  for (final e in runs.entries) {
    e.value.sort((a, b) => a.$1.compareTo(b.$1));
    var (from, to) = e.value.first;
    void flush() {
      if (to - from >= _minSigned) merged.add((from, to, e.key));
    }

    for (final (a, b) in e.value.skip(1)) {
      if (a - to <= _bridge) {
        to = math.max(to, b);
      } else {
        flush();
        (from, to) = (a, b);
      }
    }
    flush();
  }
  merged.sort((a, b) => a.$1.compareTo(b.$1));

  final out = <RouteSection>[];
  void add(double from, double to, RouteSign? sign, {bool known = true}) {
    if (to - from <= 0) return;
    final last = out.isEmpty ? null : out.last;
    final tiny = sign == null && known && to - from < _minSigned;
    if (last != null && last.known == known && (tiny || last.sign == sign)) {
      out[out.length - 1] = RouteSection(last.from, to, last.sign, known: known);
    } else {
      out.add(RouteSection(from, to, sign, known: known));
    }
  }

  void addUnsigned(double from, double to) {
    var x = from;
    for (final (a, b) in unknown) {
      if (b <= x || a >= to) continue;
      add(x, a, null);
      add(math.max(a, x), math.min(b, to), null, known: false);
      x = math.min(b, to);
    }
    add(x, to, null);
  }

  var x = 0.0;
  var k = 0;
  final open = <(double, double, RouteSign)>[];
  while (x < end) {
    while (k < merged.length && merged[k].$1 <= x + 1) {
      open.add(merged[k++]);
    }
    open.removeWhere((r) => r.$2 <= x + _minSigned / 2);
    if (open.isEmpty) {
      final next = k < merged.length ? math.max(x, merged[k].$1) : end;
      addUnsigned(x, next);
      x = next <= x ? x + 1 : next;
      continue;
    }
    final best = open.reduce((a, b) => a.$2 + _bonus(a.$3) >= b.$2 + _bonus(b.$3) ? a : b);
    add(x, best.$2, best.$3);
    x = best.$2;
  }
  return out;
}

/// Index of the section containing [along], or -1.
int sectionIndexAt(List<RouteSection> sections, double along) {
  for (var i = 0; i < sections.length; i++) {
    if (along < sections[i].to) return i;
  }
  return sections.length - 1;
}

/// The part of [sections] between two distances.
List<RouteSection> clipSections(List<RouteSection> sections, double from, double to) => [
      for (final s in sections)
        if (s.to > from + 1 && s.from < to - 1)
          RouteSection(math.max(s.from, from), math.min(s.to, to), s.sign, known: s.known),
    ];
