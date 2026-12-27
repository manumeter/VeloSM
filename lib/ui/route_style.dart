import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

/// Magenta does not occur on the supported map styles or on the signposted
/// routes overlay, so the route can't be mistaken for a road or a border.
const routeColor = Color(0xFFE6007E);

/// Second shade, telling consecutive days apart.
const routeColorAlt = Color(0xFF9C0068);

const routeDoneColor = Color(0xFF757575);

Color dayColor(int number) => number.isOdd ? routeColor : routeColorAlt;

/// The route with a dark and a white casing around the colored line.
List<Polyline> routeLines(List<LatLng> points, {Color color = routeColor, double width = 6}) => [
      Polyline(points: points, color: const Color(0xDD1B1B1B), strokeWidth: width + 5),
      Polyline(
        points: points,
        color: color,
        strokeWidth: width,
        borderColor: Colors.white,
        borderStrokeWidth: 1.5,
      ),
    ];
