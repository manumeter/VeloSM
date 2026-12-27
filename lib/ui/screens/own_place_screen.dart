import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';
import '../../models/poi.dart';
import '../../models/tour.dart';
import '../../state/tour_editor.dart';
import '../route_style.dart';
import '../widgets/base_map.dart';
import '../widgets/night_widgets.dart';

/// Lets the user put a night anywhere on the map: at a friend's, in the woods.
/// Returns the place, or null.
class OwnPlaceScreen extends StatefulWidget {
  final TourEditor editor;
  final LatLng? initial;

  /// Part of the route to show first.
  final List<LatLng> view;

  /// Distance on the route the day starts at.
  final double? dayStart;

  const OwnPlaceScreen(
      {super.key, required this.editor, this.initial, this.view = const [], this.dayStart});

  @override
  State<OwnPlaceScreen> createState() => _OwnPlaceScreenState();
}

class _OwnPlaceScreenState extends State<OwnPlaceScreen> {
  static const _reach = 20000.0;

  final _name = TextEditingController();
  late LatLng? _at = widget.initial;
  String _kind = PoiCategory.own.first.id;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  PoiOnRoute? get _place {
    final at = _at;
    if (at == null) return null;
    final m = widget.editor.track.nearest(at, radius: _reach);
    if (m == null) return null;
    final name = _name.text.trim();
    return PoiOnRoute(Poi.own(at, _kind, name: name), m.along, m.offset);
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.editor.track;
    final view = widget.view.isEmpty ? track.points : widget.view;
    final place = _place;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Own place for the night')),
      body: Column(children: [
        Expanded(
          child: BaseMap(
            initialCenter: widget.initial ?? view.first,
            initialZoom: 14,
            initialFit: widget.initial == null
                ? CameraFit.coordinates(coordinates: view, padding: const EdgeInsets.all(32))
                : null,
            onTap: (_, p) => setState(() => _at = p),
            onLongPress: (_, p) => setState(() => _at = p),
            layers: [
              PolylineLayer(polylines: routeLines(track.points), simplificationTolerance: 0.6),
              MarkerLayer(markers: [
                ...nightMarkers(widget.editor.tour),
                if (_at != null)
                  Marker(
                    point: _at!,
                    width: 44,
                    height: 44,
                    child: NightBadge(
                      Waypoint(id: 'own', position: _at!, category: _kind, name: ''),
                      highlighted: true,
                      size: 44,
                    ),
                  ),
              ]),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(
                  _at == null
                      ? 'Tap the map where you want to sleep.'
                      : place == null
                          ? 'More than ${formatDistance(_reach)} from the route.'
                          : _summary(place),
                  style: theme.textTheme.titleSmall),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  for (final c in PoiCategory.own)
                    ButtonSegment(value: c.id, icon: Icon(c.icon), label: Text(c.label)),
                ],
                selected: {_kind},
                onSelectionChanged: (v) => setState(() => _kind = v.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _name,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                    labelText: 'Name (optional)', border: OutlineInputBorder(), isDense: true),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                icon: const Icon(Icons.bedtime),
                label: const Text('Sleep here'),
                onPressed: place == null ? null : () => Navigator.pop(context, _place),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  String _summary(PoiOnRoute p) {
    final from = widget.dayStart;
    final off = p.offset < 40 ? 'on the route' : '${formatDistance(p.offset)} off the route';
    if (from == null || from >= p.along) return 'Km ${(p.along / 1000).round()}, $off';
    final climb = widget.editor.track.ascentBetween(from, p.along).round();
    return '${formatDistance(p.along - from)} · ↑ $climb m, $off';
  }
}
