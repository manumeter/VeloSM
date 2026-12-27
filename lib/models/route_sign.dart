/// A signposted cycle route (OSM route relation) as shown on signs.
class RouteSign {
  final int id;
  final String? name;
  final String? ref;

  /// INT (EuroVelo etc.), NAT, REG or LOC.
  final String? group;

  /// Waymarked Trails symbol id, null when the route has no symbol.
  final String? symbol;

  const RouteSign({required this.id, this.name, this.ref, this.group, this.symbol});

  String get title {
    final n = name, r = ref;
    if (n == null) return r ?? 'Route $id';
    return r == null || n.contains(r) ? n : '$r · $n';
  }

  /// Short text for a badge when no symbol image is available.
  String get badge {
    final r = ref ?? '';
    if (r.isNotEmpty) return r.length > 6 ? r.substring(0, 6) : r;
    final words = (name ?? '?').split(RegExp(r'[\s\-–]+')).where((w) => w.isNotEmpty);
    return words.take(3).map((w) => w[0].toUpperCase()).join();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        if (name != null) 'name': name,
        if (ref != null) 'ref': ref,
        if (group != null) 'group': group,
        if (symbol != null) 'symbol': symbol,
      };

  factory RouteSign.fromJson(Map<String, dynamic> j) => RouteSign(
        id: (j['id'] as num).toInt(),
        name: j['name'] as String?,
        ref: j['ref'] as String?,
        group: j['group'] as String?,
        symbol: j['symbol'] as String?,
      );

  @override
  bool operator ==(Object other) => other is RouteSign && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// A stretch of a leg that follows [sign], in meters from the leg start.
/// Runs of different routes may overlap.
class SignRun {
  final double from;
  final double to;
  final RouteSign sign;

  const SignRun(this.from, this.to, this.sign);

  SignRun shifted(double by) => SignRun(from + by, to + by, sign);

  Map<String, dynamic> toJson() =>
      {'from': from.round(), 'to': to.round(), 'sign': sign.toJson()};

  factory SignRun.fromJson(Map<String, dynamic> j) => SignRun(
        (j['from'] as num).toDouble(),
        (j['to'] as num).toDouble(),
        RouteSign.fromJson(j['sign'] as Map<String, dynamic>),
      );
}
