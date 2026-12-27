import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../../core/geo.dart';
import '../../core/route_sections.dart';
import '../../models/poi.dart';
import '../../models/tour.dart';
import '../../state/poi_manager.dart';
import '../../state/settings.dart';
import '../../state/tour_editor.dart';
import '../route_style.dart';
import '../widgets/base_map.dart';
import '../widgets/detour_info.dart';
import '../widgets/elevation_profile.dart';
import '../widgets/night_widgets.dart';
import '../widgets/place_finder.dart';
import '../widgets/poi_widgets.dart';
import '../widgets/sign_widgets.dart';
import 'stay_planner_screen.dart';
import 'tour_screen.dart';

/// One day of the tour: profile, signposted routes followed and places.
class StageScreen extends StatefulWidget {
  final TourEditor editor;
  final PoiManager pois;
  final int stageNumber;

  const StageScreen({super.key, required this.editor, required this.pois, required this.stageNumber});

  @override
  State<StageScreen> createState() => _StageScreenState();
}

class _StageScreenState extends State<StageScreen> {
  final map = MapController();

  @override
  void initState() {
    super.initState();
    widget.editor.addListener(_rebuild);
    widget.pois.addListener(_rebuild);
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

  Stage? get stage {
    final stages = widget.editor.tour.stages;
    final i = widget.stageNumber - 1;
    return i < stages.length ? stages[i] : null;
  }

  Future<void> _search(Stage s) async {
    final cat = context.read<Settings>().lookFor;
    if (cat == null) return;
    await widget.pois.download(widget.editor.track, {cat},
        from: s.startOffset, to: s.startOffset + s.distance);
  }

  void _planStop(Stage s) {
    final i = widget.editor.tour.waypoints.indexWhere((w) => w.id == s.start.id);
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => StayPlannerScreen(
            editor: widget.editor, pois: widget.pois, after: i <= 0 ? 'start' : s.start.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = stage;
    if (s == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('This day no longer exists.')));
    }
    final tour = widget.editor.tour;
    final track = widget.editor.track;
    final from = s.startOffset, to = s.startOffset + s.distance;
    final cat = context.watch<Settings>().lookFor;
    final placed = [
      if (cat != null)
        for (final p in widget.pois.placed(track))
          if (p.poi.category == cat && p.along >= from && p.along <= to) p,
    ];
    final stagePoints = <LatLng>[
      for (var li = s.firstLeg; li < s.endLeg; li++)
        ...(tour.legs[li]?.points ?? [tour.waypoints[li].position, tour.waypoints[li + 1].position]),
    ];
    final date = dayDate(tour, s.number);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text('Day ${s.number}${date.isEmpty ? '' : ' · $date'}')),
      body: ListView(children: [
        SizedBox(
          height: 220,
          child: BaseMap(
            controller: map,
            initialFit: stagePoints.length > 1
                ? CameraFit.coordinates(coordinates: stagePoints, padding: const EdgeInsets.all(24))
                : null,
            initialCenter: s.start.position,
            initialZoom: 11,
            layers: [
              PolylineLayer(polylines: [
                ...routeLines(stagePoints, color: dayColor(s.number), width: 5),
              ], simplificationTolerance: 0.6),
              MarkerLayer(markers: [
                for (final p in placed.take(200)) poiMarker(p.poi, size: 22, onTap: () => _showPoi(p)),
                ...nightMarkers(tour),
              ]),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.title, style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text([
              formatDistance(s.distance),
              '↑ ${s.ascent.round()} m',
              '↓ ${s.descent.round()} m',
              'km ${(from / 1000).round()}–${(to / 1000).round()} of the tour',
            ].join(' · ')),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ElevationProfile(data: track.profile(from: from, to: to)),
        ),
        const Divider(),
        ListTile(title: Text('Routes you follow', style: theme.textTheme.titleMedium)),
        for (final r in clipSections(widget.editor.sections, from, to))
          SectionTile(r, origin: from),
        const Divider(),
        PlaceFinder(
          track: track,
          pois: widget.pois,
          from: from,
          to: to,
          origin: from,
          night: s.end.overnight && nightChosen(s.end) ? s.end.name : null,
          onTap: _showPoi,
          onSearch: () => unawaited(_search(s)),
        ),
        const SizedBox(height: 12),
        if (s.end.overnight)
          NightTile(
            stage: s,
            onOpen: () => showNight(context, widget.editor, widget.pois, s,
                onShow: () => map.move(s.end.position, 14)),
            onChoose: () => chooseNight(context, widget.editor, widget.pois, s),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.bedtime),
              label: const Text('Plan a night on this day'),
              onPressed: () => _planStop(s),
            ),
          ),
        const SizedBox(height: 32),
      ]),
    );
  }

  Future<void> _showPoi(PoiOnRoute p) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => PoiDetails(
        poi: p.poi,
        onRoute: p,
        currentAlong: stage?.startOffset ?? 0,
        detour: p.offset > 40 ? DetourInfo(editor: widget.editor, place: p) : null,
        actions: [
          if (p.poi.cat.isSleep)
            FilledButton.icon(
              icon: const Icon(Icons.bedtime),
              label: const Text('Sleep here'),
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(sleepAtWithProgress(context, widget.editor, p));
              },
            ),
        ],
      ),
    );
  }
}
