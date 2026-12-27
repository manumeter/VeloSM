import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../../core/geo.dart';
import '../../core/route_track.dart';
import '../../models/poi.dart';
import '../../state/app_state.dart';
import '../../state/poi_manager.dart';
import '../../state/tour_editor.dart';
import '../route_style.dart';
import '../ui_utils.dart';
import '../widgets/base_map.dart';
import '../widgets/detour_info.dart';
import '../widgets/poi_widgets.dart';

/// Makes [p] an overnight stop behind a progress dialog.
Future<void> sleepAtWithProgress(BuildContext context, TourEditor editor, PoiOnRoute p) async {
  final exact = await runWithProgress(
      context, 'Adding ${p.poi.name}…', () => editor.sleepAt(p));
  if (!context.mounted) return;
  showInfo(
      context,
      exact
          ? 'Overnight stop: ${p.poi.name}'
          : 'Overnight stop: ${p.poi.name}. The way from the route to it could not be calculated.');
}

/// A point days are planned from: the start, the rider or an overnight stop.
class _Anchor {
  final String id;
  final String label;
  final double along;

  const _Anchor(this.id, this.label, this.along);
}

/// Plans overnight stops one after the other. Lists places to sleep with
/// distance and climb from the previous stop and from the rider.
class StayPlannerScreen extends StatefulWidget {
  final TourEditor editor;
  final PoiManager pois;

  /// Rider's distance from the tour start, if known.
  final double? here;

  /// Overnight waypoint to plan from (default: the last one ahead).
  final String? after;

  const StayPlannerScreen(
      {super.key, required this.editor, required this.pois, this.here, this.after});

  @override
  State<StayPlannerScreen> createState() => _StayPlannerScreenState();
}

class _StayPlannerScreenState extends State<StayPlannerScreen> {
  final map = MapController();
  double? _here;
  String? _anchorId;
  RangeValues _range = const RangeValues(40, 120);

  @override
  void initState() {
    super.initState();
    _here = widget.here;
    _anchorId = widget.after;
    widget.editor.addListener(_rebuild);
    widget.pois.addListener(_rebuild);
    if (_here == null) unawaited(_locate());
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    widget.editor.removeListener(_rebuild);
    widget.pois.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  /// Uses the last known position, without asking for permission.
  Future<void> _locate() async {
    try {
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) return;
      final p = await Geolocator.getLastKnownPosition();
      if (p == null || !mounted) return;
      final m = track.nearest(LatLng(p.latitude, p.longitude), radius: 5000);
      if (m != null) setState(() => _here = m.along);
    } catch (_) {
      // Planning works without a position.
    }
  }

  RouteTrack get track => widget.editor.track;

  List<_Anchor> get _anchors {
    final tour = widget.editor.tour;
    final here = _here;
    final out = [
      _Anchor('start', tour.waypoints.firstOrNull?.name ?? 'Start of the tour', 0),
      if (here != null) _Anchor('here', 'My position', here),
    ];
    for (final s in tour.stages) {
      if (s.end.overnight) {
        out.add(_Anchor(s.end.id, s.end.name ?? 'Night ${s.number}', s.startOffset + s.distance));
      }
    }
    return out..sort((a, b) => a.along.compareTo(b.along));
  }

  _Anchor get _anchor {
    final all = _anchors;
    for (final a in all) {
      if (a.id == _anchorId) return a;
    }
    return all.last;
  }

  (double, double) _window(_Anchor a) => (
        (a.along + _range.start * 1000).clamp(0, track.length).toDouble(),
        (a.along + _range.end * 1000).clamp(0, track.length).toDouble(),
      );

  Future<void> _search() async {
    if (track.isEmpty || !widget.pois.loaded) return;
    final kind = context.read<AppState>().settings.sleepKind;
    final (from, to) = _window(_anchor);
    await widget.pois.download(track, {kind}, from: from, to: to);
  }

  void _select(String? id) {
    setState(() => _anchorId = id);
    _fit();
    unawaited(_search());
  }

  void _fit() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final (from, to) = _window(_anchor);
        fitTo(map, _line(from, to), padding: const EdgeInsets.all(24));
      });

  List<LatLng> _line(double from, double to) => [
        track.pointAt(from),
        for (var i = 0; i < track.points.length; i++)
          if (track.cumulative[i] > from && track.cumulative[i] < to) track.points[i],
        track.pointAt(to),
      ];

  Future<void> _sleepAt(PoiOnRoute p) async {
    await sleepAtWithProgress(context, widget.editor, p);
    if (!mounted) return;
    final stop = widget.editor.tour.waypoints.where((w) => w.poiId == p.poi.id).lastOrNull;
    _select(stop?.id);
  }

  Future<void> _details(PoiOnRoute p) => showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => PoiDetails(
          poi: p.poi,
          onRoute: p,
          currentAlong: _anchor.along,
          detour: p.offset > 40 ? DetourInfo(editor: widget.editor, place: p) : null,
          actions: [
            FilledButton.icon(
              icon: const Icon(Icons.bedtime),
              label: const Text('Sleep here'),
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_sleepAt(p));
              },
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppState>().settings;
    if (track.isEmpty) {
      return Scaffold(
          appBar: AppBar(title: const Text('Plan nights')),
          body: const Center(child: Text('Plan a route first.')));
    }
    final kind = settings.sleepKind;
    final anchor = _anchor;
    final here = _here;
    final (from, to) = _window(anchor);
    final found = [
      for (final p in widget.pois.placed(track))
        if (p.poi.category == kind && p.along >= from && p.along <= to) p,
    ];
    final theme = Theme.of(context);
    final complete = widget.pois.covered(track, {kind}, from: from, to: to);
    return Scaffold(
      appBar: AppBar(title: const Text('Plan nights')),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        SizedBox(
          height: 220,
          child: BaseMap(
            controller: map,
            initialFit: CameraFit.coordinates(
                coordinates: _line(from, to), padding: const EdgeInsets.all(24), maxZoom: 14),
            layers: [
              PolylineLayer(polylines: [
                Polyline(points: track.points, color: routeDoneColor, strokeWidth: 3),
                ...routeLines(_line(from, to)),
              ], simplificationTolerance: 0.6),
              MarkerLayer(markers: [
                for (final p in found.take(200)) poiMarker(p.poi, onTap: () => _details(p)),
              ]),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: DropdownButtonFormField<String>(
            key: ValueKey((anchor.id, _anchors.length)),
            initialValue: anchor.id,
            isExpanded: true,
            decoration: const InputDecoration(
                labelText: 'Ride on from', border: OutlineInputBorder(), isDense: true),
            items: [
              for (final a in _anchors)
                DropdownMenuItem(
                  value: a.id,
                  child: Text('${a.label} · km ${(a.along / 1000).round()}',
                      overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _select,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              for (final id in PoiCategory.sleepIds)
                ButtonSegment(
                    value: id,
                    icon: Icon(PoiCategory.byId(id)!.icon),
                    tooltip: PoiCategory.byId(id)!.label),
            ],
            selected: {kind},
            onSelectionChanged: (v) {
              settings.sleepKind = v.first;
              setState(() {});
              unawaited(_search());
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text('${PoiCategory.byId(kind)!.label} after '
              '${_range.start.round()}–${_range.end.round()} km'),
        ),
        RangeSlider(
          values: _range,
          max: 200,
          divisions: 20,
          labels: RangeLabels('${_range.start.round()} km', '${_range.end.round()} km'),
          onChanged: (v) {
            if (v.end - v.start >= 10) setState(() => _range = v);
          },
          onChangeEnd: (_) {
            _fit();
            unawaited(_search());
          },
        ),
        if (widget.pois.downloading)
          const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator())
        else if (!complete)
          ListTile(
            leading: const Icon(Icons.cloud_off),
            title: Text(widget.pois.error ?? 'Not searched yet'),
            trailing: TextButton(onPressed: _search, child: const Text('Search')),
          )
        else if (found.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Nothing found here. Try another kind of place or a wider range.'),
          ),
        for (final p in found)
          ListTile(
            leading: PoiBadge(p.poi.cat),
            title: Text(p.poi.name),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_way(anchor.along, p),
                  style: theme.textTheme.titleSmall),
              if (here != null && anchor.id != 'here' && here < p.along)
                Text('From here: ${_way(here, p)}'),
              Text(p.offset < 30
                  ? 'On the route'
                  : '≈ ${formatDistance(p.detour)} detour (${formatDistance(p.offset)} off route)'),
            ]),
            isThreeLine: true,
            trailing: IconButton(
              icon: const Icon(Icons.bedtime_outlined),
              tooltip: 'Sleep here',
              onPressed: () => _sleepAt(p),
            ),
            onTap: () => _details(p),
          ),
        if (widget.editor.tour.stages.any((s) => s.end.overnight)) ...[
          const Divider(),
          ListTile(title: Text('Planned nights', style: theme.textTheme.titleMedium)),
          for (final s in widget.editor.tour.stages)
            if (s.end.overnight)
              ListTile(
                leading: CircleAvatar(
                    backgroundColor: dayColor(s.number),
                    foregroundColor: Colors.white,
                    child: Text('${s.number}')),
                title: Text(s.end.name ?? 'Night ${s.number}'),
                subtitle: Text('${formatDistance(s.distance)} · ↑ ${s.ascent.round()} m'),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Remove this stop',
                  onPressed: () => widget.editor.toggleOvernight(
                      widget.editor.tour.waypoints.indexWhere((w) => w.id == s.end.id)),
                ),
                onTap: () => _select(s.end.id),
              ),
        ],
      ]),
    );
  }

  String _way(double from, PoiOnRoute p) =>
      '${formatDistance(p.along - from)} · ↑ ${track.ascentBetween(from, p.along).round()} m';
}
