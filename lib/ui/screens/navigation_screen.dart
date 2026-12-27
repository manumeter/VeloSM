import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/geo.dart';
import '../../core/route_track.dart';
import '../../models/poi.dart';
import '../../models/tour.dart';
import '../../services/brouter_service.dart';
import '../../state/app_state.dart';
import '../../state/navigation.dart';
import '../../state/poi_manager.dart';
import '../../state/tour_editor.dart';
import '../route_style.dart';
import '../ui_utils.dart';
import '../widgets/base_map.dart';
import '../widgets/detour_info.dart';
import '../widgets/elevation_profile.dart';
import '../widgets/follow_camera.dart';
import '../widgets/night_widgets.dart';
import '../widgets/place_finder.dart';
import '../widgets/poi_widgets.dart';
import '../widgets/sign_widgets.dart';
import 'stay_planner_screen.dart';
import 'tour_screen.dart' show pickCategories;

/// Riding view: the map follows the position along the tour; shows turns,
/// the signposted route being followed, tonight's place and day stops ahead.
class NavigationScreen extends StatefulWidget {
  final Tour tour;

  /// Shared with the planner when opened from there.
  final TourEditor? editor;
  final PoiManager? pois;

  const NavigationScreen({super.key, required this.tour, this.editor, this.pois});

  @override
  State<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends State<NavigationScreen> with SingleTickerProviderStateMixin {
  late final TourEditor editor;
  late final PoiManager pois;
  late final NavigationController nav;
  late final FollowCamera camera;
  final map = MapController();

  // Simplified copy of the route for drawing.
  RouteTrack? _drawn;
  List<LatLng> _drawPts = const [];
  List<double> _drawAlong = const [];

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    editor = widget.editor ?? TourEditor(app, widget.tour);
    pois = widget.pois ?? PoiManager(app, widget.tour);
    camera = FollowCamera(
      map: map,
      vsync: this,
      headingUp: app.settings.headingUp,
      onChanged: _rebuild,
    );
    nav = NavigationController(app: app, editor: editor, pois: pois)..addListener(_onNav);
    if (!pois.loaded) unawaited(pois.load());
    unawaited(editor.lookUpSigns());
    if (app.settings.keepScreenOn) unawaited(WakelockPlus.enable());
    unawaited(_start());
  }

  Future<void> _start() async {
    final ok = await nav.start();
    if (!ok && mounted) {
      showError(context, '${nav.error} You can still simulate a ride from the menu.');
    }
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onNav() {
    if (!mounted) return;
    setState(() {});
    final p = nav.position;
    if (p != null) camera.update(p, nav.heading);
  }

  @override
  void dispose() {
    nav.removeListener(_onNav);
    nav.dispose();
    camera.dispose();
    if (widget.pois == null) pois.dispose();
    if (widget.editor == null) editor.dispose();
    unawaited(WakelockPlus.disable());
    super.dispose();
  }

  void _syncDrawing() {
    final track = nav.track;
    if (identical(_drawn, track)) return;
    _drawn = track;
    final keep = simplifyIndices(track.points, 4);
    _drawPts = [for (final i in keep) track.points[i]];
    _drawAlong = [for (final i in keep) track.cumulative[i]];
  }

  int _drawIndex(double along) {
    var lo = 0, hi = _drawAlong.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_drawAlong[mid] <= along) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  List<Widget> _layers() {
    _syncDrawing();
    final m = nav.match;
    final p = nav.position;
    final along = nav.along;
    final split = _drawIndex(along);
    final here = nav.track.pointAt(along);
    final done = along <= 0 ? <LatLng>[] : [..._drawPts.sublist(0, split + 1), here];
    final ahead = along <= 0 ? _drawPts : [here, ..._drawPts.sublist(split + 1)];
    return [
      PolylineLayer(simplificationTolerance: 0.6, polylines: [
        if (done.length > 1)
          Polyline(
              points: done,
              color: routeDoneColor,
              strokeWidth: 5,
              borderColor: Colors.white,
              borderStrokeWidth: 1),
        if (ahead.length > 1) ...routeLines(ahead, width: 7),
        if (nav.offRoute && m != null)
          Polyline(
            points: [p!, nav.track.pointAt(m.along)],
            color: Colors.black87,
            strokeWidth: 3,
            pattern: const StrokePattern.dotted(spacingFactor: 2),
          ),
      ]),
      MarkerLayer(markers: [
        for (final p in nav.upcoming.take(150)) poiMarker(p.poi, onTap: () => _showPoi(p)),
        ...nightMarkers(editor.tour, onTap: _openNight),
        if (p != null)
          Marker(
            point: p,
            width: 48,
            height: 48,
            child: Transform.rotate(
              angle: (nav.heading ?? 0) * 3.14159265 / 180,
              child: _Puck(directed: nav.heading != null),
            ),
          ),
      ]),
    ];
  }

  Future<void> _showPoi(PoiOnRoute p) => showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => PoiDetails(
          poi: p.poi,
          onRoute: p,
          currentAlong: nav.along,
          detour: p.offset > 40 ? DetourInfo(editor: editor, place: p) : null,
          actions: [
            OutlinedButton.icon(
              icon: const Icon(Icons.center_focus_strong),
              label: const Text('Show'),
              onPressed: () {
                Navigator.pop(ctx);
                camera.look(p.poi.position);
              },
            ),
            if (p.poi.cat.isSleep)
              FilledButton.icon(
                icon: const Icon(Icons.bedtime),
                label: const Text('Sleep here'),
                onPressed: () {
                  Navigator.pop(ctx);
                  unawaited(sleepAtWithProgress(context, editor, p));
                },
              ),
          ],
        ),
      );

  Future<void> _reroute() async {
    final next = nav.nextWaypointAt;
    final rejoin = nav.rejoinAt;
    final choice = await showModalBottomSheet<double>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.merge),
            title: const Text('Back to the planned route'),
            subtitle: const Text('Joins it a bit further ahead'),
            onTap: () => Navigator.pop(ctx, rejoin),
          ),
          if (next > rejoin)
            ListTile(
              leading: const Icon(Icons.alt_route),
              title: const Text('New route to the next stop'),
              subtitle: Text(_stopName(next)),
              onTap: () => Navigator.pop(ctx, next),
            ),
        ]),
      ),
    );
    if (choice == null || !mounted) return;
    try {
      await runWithProgress(context, 'Calculating the new route…', () => nav.reroute(choice));
    } catch (e) {
      if (mounted) showError(context, 'No new route: $e');
    }
  }

  String _stopName(double at) {
    var d = 0.0;
    for (var i = 0; i < editor.tour.legs.length; i++) {
      d += editor.tour.legs[i]?.distance ?? 0;
      if ((d - at).abs() < 60) return editor.tour.waypoints[i + 1].name ?? 'Waypoint ${i + 2}';
    }
    return 'Next waypoint';
  }

  void _openNight(Stage s) => unawaited(nightChosen(s.end)
      ? showNight(context, editor, pois, s,
          here: nav.along, onShow: () => camera.look(s.end.position))
      : chooseNight(context, editor, pois, s, here: nav.along));

  Future<void> _planNights() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
          builder: (_) => StayPlannerScreen(editor: editor, pois: pois, here: nav.along)),
    );
  }

  Future<void> _download(double to) async {
    final settings = context.read<AppState>().settings;
    final cats = await pickCategories(context, settings.poiCategories,
        title: 'Keep which places for offline use?');
    if (cats == null) return;
    settings.poiCategories = cats;
    await pois.download(nav.track, cats, from: nav.along, to: to);
    if (pois.error != null && mounted) showError(context, pois.error!);
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'sim':
        final kmh = await promptText(context, 'Simulated speed (km/h)',
            initial: '60', keyboard: TextInputType.number);
        final speed = double.tryParse(kmh ?? '');
        if (speed != null && speed > 0) {
          camera.follow();
          nav.simulate(kmh: speed);
        }
      case 'stopsim':
        nav.stopSimulation();
      case 'dlday':
        await _download(nav.along + nav.stageRemaining);
      case 'dlall':
        await _download(nav.track.length);
      case 'profile':
        await _showProfile();
    }
  }

  Future<void> _showProfile() async {
    final track = nav.track;
    final s = nav.currentStage;
    final from = s?.startOffset ?? 0;
    final to = s == null ? track.length : s.startOffset + s.distance;
    await showModalBottomSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(s == null ? 'Elevation' : 'Day ${s.number}: ${s.title}'),
            const SizedBox(height: 8),
            ElevationProfile(data: track.profile(from: from, to: to), marker: nav.along, height: 180),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final track = nav.track;
    final scheme = Theme.of(context).colorScheme;
    // The rider sits in the middle of the area not covered by the sheet, a
    // bit lower in heading-up mode to see more of the road ahead.
    camera.offsetY = MediaQuery.sizeOf(context).height * (camera.headingUp ? 0.02 : -0.06);
    return Scaffold(
      appBar: AppBar(
        title: Text(editor.tour.name),
        actions: [
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'profile', child: Text('Elevation profile')),
              const PopupMenuItem(value: 'dlday', child: Text('Download places: rest of the day')),
              const PopupMenuItem(value: 'dlall', child: Text('Download places: rest of the tour')),
              nav.simulating
                  ? const PopupMenuItem(value: 'stopsim', child: Text('Stop simulation'))
                  : const PopupMenuItem(value: 'sim', child: Text('Simulate ride')),
            ],
          ),
        ],
      ),
      body: Stack(children: [
        Listener(
          onPointerDown: (_) => camera.pointerDown(),
          onPointerUp: (_) => camera.pointerUp(),
          onPointerCancel: (_) => camera.pointerUp(),
          child: BaseMap(
            controller: map,
            initialCenter: track.isEmpty ? const LatLng(48.5, 9.0) : track.points.first,
            initialZoom: 15,
            onMapReady: camera.ready,
            onMapEvent: camera.onMapEvent,
            layers: track.isEmpty ? const [] : _layers(),
          ),
        ),
        Positioned(
          top: 8,
          left: 8,
          right: 8,
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            _TopBanner(nav: nav, onReroute: _reroute),
            if (!nav.offRoute) SignBanner(ahead: nav.sectionsAhead, along: nav.along),
            const SizedBox(height: 8),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              LookForChip(onHidden: () => unawaited(nav.fetchLookFor())),
              const Spacer(),
              FloatingActionButton.small(
                heroTag: 'heading',
                tooltip: camera.headingUp ? 'Riding direction up' : 'North up',
                backgroundColor: camera.headingUp ? scheme.primaryContainer : scheme.surface,
                foregroundColor: camera.headingUp ? scheme.onPrimaryContainer : scheme.onSurface,
                onPressed: () {
                  final up = !camera.headingUp;
                  context.read<AppState>().settings.headingUp = up;
                  camera.setHeadingUp(up);
                },
                child: Icon(camera.headingUp ? Icons.navigation : Icons.explore),
              ),
            ]),
            const SizedBox(height: 8),
            if (!camera.following)
              FloatingActionButton.small(
                heroTag: 'follow',
                tooltip: 'Back to my position',
                onPressed: camera.follow,
                child: const Icon(Icons.my_location),
              ),
          ]),
        ),
        DraggableScrollableSheet(
          initialChildSize: 0.3,
          minChildSize: 0.14,
          maxChildSize: 0.85,
          builder: (ctx, scroll) => Material(
            elevation: 8,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                const SheetHandle(),
                if (!track.isEmpty) _Tonight(nav: nav, onOpen: _openNight, onPlan: _planNights),
                _Stats(nav: nav),
                if (!track.isEmpty)
                  PlaceFinder(
                    track: track,
                    pois: pois,
                    from: nav.along,
                    to: nav.dayStopsEnd,
                    night: nav.dayStopsNight?.end.name,
                    origin: nav.along,
                    onTap: _showPoi,
                    onSearch: () => unawaited(nav.fetchLookFor()),
                  ),
                if (nav.tonight != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.bedtime),
                      label: const Text('Plan the next nights'),
                      onPressed: _planNights,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ]),
    );
  }
}

/// The rider's position, pointing in the riding direction.
class _Puck extends StatelessWidget {
  final bool directed;

  const _Puck({required this.directed});

  @override
  Widget build(BuildContext context) => Center(
        child: Container(
          width: directed ? 42 : 24,
          height: directed ? 42 : 24,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black87, width: 2),
            boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black38)],
          ),
          child: Icon(directed ? Icons.navigation : Icons.circle,
              color: Colors.black87, size: directed ? 30 : 14),
        ),
      );
}

IconData turnIcon(int command) => switch (command) {
      2 => Icons.turn_left,
      3 => Icons.turn_slight_left,
      4 => Icons.turn_sharp_left,
      5 => Icons.turn_right,
      6 => Icons.turn_slight_right,
      7 => Icons.turn_sharp_right,
      8 => Icons.fork_left,
      9 => Icons.fork_right,
      10 || 11 => Icons.u_turn_left,
      12 => Icons.u_turn_right,
      14 || 15 => Icons.roundabout_right,
      17 => Icons.turn_slight_left,
      18 => Icons.turn_slight_right,
      _ => Icons.straight,
    };

class _TopBanner extends StatelessWidget {
  final NavigationController nav;
  final VoidCallback onReroute;

  const _TopBanner({required this.nav, required this.onReroute});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (nav.position == null) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.gps_not_fixed),
          title: Text(nav.error ?? 'Waiting for GPS…'),
        ),
      );
    }
    if (nav.offRoute) {
      return Card(
        color: scheme.errorContainer,
        child: ListTile(
          leading: const Icon(Icons.wrong_location),
          title: const Text('Off route'),
          subtitle: Text(nav.match == null
              ? 'Far away from the tour'
              : '${formatDistance(nav.match!.offset)} from the tour'),
          trailing: FilledButton(onPressed: onReroute, child: const Text('Reroute')),
        ),
      );
    }
    final hint = nav.nextHint;
    if (hint == null) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.straight),
          title: Text('Follow the route · ${formatDistance(nav.remaining)} to the finish'),
        ),
      );
    }
    return Card(
      color: scheme.primaryContainer,
      child: ListTile(
        leading: Icon(turnIcon(hint.command), size: 40),
        title: Text(formatDistance(hint.along - nav.along),
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        subtitle: Text(turnText(hint.command, hint.exit)),
      ),
    );
  }
}

/// Where the day ends: always the first thing in the sheet.
class _Tonight extends StatelessWidget {
  final NavigationController nav;
  final ValueChanged<Stage> onOpen;
  final VoidCallback onPlan;

  const _Tonight({required this.nav, required this.onOpen, required this.onPlan});

  @override
  Widget build(BuildContext context) {
    final s = nav.tonight;
    if (s == null) {
      return ListTile(
        dense: true,
        leading: const Icon(Icons.bedtime_outlined, size: 32),
        title: const Text('Tonight: not planned'),
        subtitle: Text('${formatDistance(nav.remaining)} to the finish'),
        trailing: TextButton(onPressed: onPlan, child: const Text('Choose a place')),
        onTap: onPlan,
      );
    }
    final left = nav.distanceTo(s);
    final climb = nav.track.ascentBetween(nav.along, s.startOffset + s.distance);
    return ListTile(
      dense: true,
      leading: NightBadge(s.end, size: 32),
      title: Text('Tonight: ${nightName(s.end)}', overflow: TextOverflow.ellipsis),
      subtitle: Text(left == 0 ? 'You are here' : '${formatDistance(left)} · ↑ ${climb.round()} m'),
      trailing: nightChosen(s.end)
          ? const Icon(Icons.more_horiz)
          : TextButton(onPressed: () => onOpen(s), child: const Text('Choose a place')),
      onTap: () => onOpen(s),
    );
  }
}

class _Stats extends StatelessWidget {
  final NavigationController nav;

  const _Stats({required this.nav});

  @override
  Widget build(BuildContext context) {
    final stage = nav.currentStage;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        _Stat('Day', stage == null ? '–' : '${stage.number}', 'of ${nav.tour.dayCount}'),
        _Stat('Tour', formatDistance(nav.remaining), 'to finish'),
        if (nav.speed != null && nav.speed! > 0.5)
          _Stat('Speed', '${(nav.speed! * 3.6).round()}', 'km/h'),
      ]),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label, value, unit;

  const _Stat(this.label, this.value, this.unit);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(children: [
      Text(label, style: t.bodySmall),
      Text(value, style: t.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
      Text(unit, style: t.bodySmall),
    ]);
  }
}
