import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../../core/geo.dart';
import '../../models/tour.dart';
import '../route_style.dart';
import '../theme.dart';
import '../widgets/base_map.dart';
import '../widgets/night_widgets.dart';

/// Changes the order of all places of a tour. Returns the ids of the places
/// kept, in their new order, or null.
class OrderScreen extends StatefulWidget {
  final Tour tour;

  const OrderScreen({super.key, required this.tour});

  @override
  State<OrderScreen> createState() => _OrderScreenState();
}

class _OrderScreenState extends State<OrderScreen> {
  final _map = MapController();
  late final _places = [...widget.tour.waypoints];

  /// Names of unnamed places count in the original order.
  late final _names = {
    for (final (i, w) in widget.tour.waypoints.indexed)
      w.id: w.name ?? (w.overnight ? 'End of a day' : 'Waypoint ${i + 1}'),
  };

  bool get _changed =>
      _places.length != widget.tour.waypoints.length ||
      _places.indexed.any((e) => widget.tour.waypoints[e.$1].id != e.$2.id);

  double _crow(int i) => i == 0 ? 0 : haversine(_places[i - 1].position, _places[i].position);

  @override
  Widget build(BuildContext context) {
    final line = [for (final w in _places) w.position];
    var total = 0.0;
    for (var i = 1; i < _places.length; i++) {
      total += _crow(i);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Change order')),
      body: Column(children: [
        Expanded(
          flex: 2,
          child: BaseMap(
            controller: _map,
            initialFit:
                CameraFit.coordinates(coordinates: line, padding: const EdgeInsets.all(36), maxZoom: 14),
            layers: [
              PolylineLayer(polylines: routeLines(line, width: 3)),
              MarkerLayer(markers: [
                for (final (i, w) in _places.indexed)
                  Marker(point: w.position, width: 28, height: 28, child: _Number(i + 1)),
              ]),
            ],
          ),
        ),
        Expanded(
          flex: 3,
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            header: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text('≈ ${formatDistance(total)} as the crow flies. Drag places to reorder them.'),
            ),
            itemCount: _places.length,
            onReorderItem: (from, to) =>
                setState(() => _places.insert(to, _places.removeAt(from))),
            itemBuilder: (_, i) {
              final w = _places[i];
              return ReorderableDelayedDragStartListener(
                key: ValueKey(w.id),
                index: i,
                child: ListTile(
                  leading: _Number(i + 1),
                  title: Text(_names[w.id]!),
                  subtitle: Text([
                    if (w.overnight) 'Night',
                    if (i == 0) 'Start' else '≈ ${formatDistance(_crow(i))} from ${_names[_places[i - 1].id]}',
                  ].join(' · ')),
                  onTap: () => _map.move(w.position, 12),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (w.overnight) NightBadge(w, size: 28),
                    IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: 'Remove',
                      onPressed:
                          _places.length > 2 ? () => setState(() => _places.removeAt(i)) : null,
                    ),
                    ReorderableDragStartListener(
                      index: i,
                      child: const Padding(
                          padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle)),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(children: [
              Expanded(
                child: OutlinedButton(
                    onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _changed
                      ? () => Navigator.pop(context, [for (final w in _places) w.id])
                      : null,
                  child: const Text('Recalculate'),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _Number extends StatelessWidget {
  final int number;

  const _Number(this.number);

  @override
  Widget build(BuildContext context) => Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: ink, shape: BoxShape.circle, border: Border.all(color: cream, width: 2)),
        child: Text('$number',
            textScaler: TextScaler.noScaling,
            style: const TextStyle(color: cream, fontSize: 12, fontWeight: FontWeight.bold)),
      );
}
