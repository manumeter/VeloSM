import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../../core/geo.dart';
import '../../models/poi.dart';
import '../../models/tour.dart';
import '../../services/brouter_service.dart';
import '../../state/app_state.dart';
import '../../state/poi_manager.dart';
import '../../state/settings.dart';
import '../../state/tour_editor.dart';
import '../route_style.dart';
import '../ui_utils.dart';
import '../widgets/base_map.dart';
import '../widgets/cycle_routes_tile.dart';
import '../widgets/detour_info.dart';
import '../widgets/night_widgets.dart';
import '../widgets/place_finder.dart';
import '../widgets/poi_widgets.dart';
import '../widgets/sign_widgets.dart';
import 'navigation_screen.dart';
import 'order_screen.dart';
import 'own_place_screen.dart';
import 'place_search_screen.dart';
import 'stage_screen.dart';
import 'stay_planner_screen.dart';

String dayDate(Tour tour, int dayNumber) {
  final start = tour.startDate;
  if (start == null) return '';
  final d = start.add(Duration(days: dayNumber - 1));
  const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${wd[d.weekday - 1]} ${d.day}.${d.month}.';
}

enum _Tab { days, routes, dayStops }

/// Tour planner: map with waypoints and route; days and nights, signposted
/// routes followed and day stops.
class TourScreen extends StatefulWidget {
  final Tour tour;

  const TourScreen({super.key, required this.tour});

  @override
  State<TourScreen> createState() => _TourScreenState();
}

class _TourScreenState extends State<TourScreen> {
  late final TourEditor editor;
  late final PoiManager pois;
  final map = MapController();
  int? _moving;
  _Tab _tab = _Tab.days;
  LatLngBounds? _visible;
  double _zoom = 5;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    editor = TourEditor(app, widget.tour)..addListener(_rebuild);
    pois = PoiManager(app, widget.tour)..addListener(_rebuild);
    unawaited(pois.load());
    unawaited(editor.routeMissing());
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    editor.removeListener(_rebuild);
    pois.removeListener(_rebuild);
    editor.dispose();
    pois.dispose();
    super.dispose();
  }

  Tour get tour => editor.tour;

  void _fitTour() {
    final pts = [for (final w in tour.waypoints) w.position];
    if (tour.legs.whereType<Leg>().isNotEmpty) {
      final b = GeoBounds.of(editor.track.points);
      pts.addAll([LatLng(b.south, b.west), LatLng(b.north, b.east)]);
    }
    fitTo(map, pts, padding: const EdgeInsets.fromLTRB(40, 100, 40, 260));
  }

  // ---------------------------------------------------------------- map

  List<Polyline>? _lines;
  Object? _linesKey;

  /// Route polylines, rebuilt only when the tour changes (keeping the same
  /// list lets flutter_map reuse its projection while panning).
  List<Polyline> _routeLines() {
    // `updated` changes on every edit, including overnight flags (day colors).
    final key = (tour.updated, tour.waypoints.length, editor.legErrors.length);
    if (_lines != null && _linesKey == key) return _lines!;
    final lines = <Polyline>[];
    final stages = tour.stages;
    for (final s in stages) {
      for (var li = s.firstLeg; li < s.endLeg; li++) {
        final leg = tour.legs[li];
        if (leg == null || leg.source == LegSource.straight) {
          lines.add(Polyline(
            points: leg?.points ?? [tour.waypoints[li].position, tour.waypoints[li + 1].position],
            color: editor.legError(li) != null ? Colors.red : Colors.grey,
            strokeWidth: 3,
            pattern: StrokePattern.dashed(segments: const [8, 8]),
          ));
        } else {
          lines.addAll(routeLines(leg.points, color: dayColor(s.number), width: 5));
        }
      }
    }
    _linesKey = key;
    return _lines = lines;
  }

  List<Widget> _layers() {
    return [
      PolylineLayer(polylines: _routeLines(), simplificationTolerance: 0.6),
      MarkerLayer(markers: _poiMarkers()),
      MarkerLayer(markers: _waypointMarkers()),
    ];
  }

  List<Marker> _poiMarkers() {
    final cat = context.read<AppState>().settings.lookFor;
    if (_zoom < 11 || _visible == null || cat == null) return const [];
    final out = <Marker>[];
    for (final p in pois.placed(editor.track)) {
      if (p.poi.category != cat || !_visible!.contains(p.poi.position)) continue;
      out.add(poiMarker(p.poi, size: 26, onTap: () => _poiTapped(p)));
      if (out.length > 300) break;
    }
    return out;
  }

  List<Marker> _waypointMarkers() {
    final wps = tour.waypoints;
    final stages = tour.stages;
    final dayOf = <String, int>{for (final s in stages) s.end.id: s.number};
    return [
      for (var i = 0; i < wps.length; i++)
        Marker(
          point: wps[i].position,
          width: 40,
          height: 40,
          child: GestureDetector(
            onTap: () => _waypointTapped(i),
            child: dayOf[wps[i].id] != null && wps[i].overnight
                ? NightBadge(wps[i], number: dayOf[wps[i].id], highlighted: _moving == i)
                : _WaypointIcon(
                    kind: i == 0
                        ? _WpKind.start
                        : i == wps.length - 1
                            ? _WpKind.end
                            : _WpKind.via,
                    highlighted: _moving == i,
                  ),
          ),
        ),
    ];
  }

  String _wpName(int i) => tour.waypoints[i].name ?? 'waypoint ${i + 1}';

  void _onTap(TapPosition _, LatLng p) {
    if (_moving != null) {
      editor.moveWaypoint(_moving!, p);
      setState(() => _moving = null);
    }
  }

  Future<void> _onLongPress(TapPosition _, LatLng p) async {
    final leg = editor.bestLeg(p);
    final onRoute = tour.legs.isEmpty ? null : editor.track.nearest(p, radius: 300);
    final sleepable = tour.legs.isNotEmpty && editor.track.nearest(p, radius: 20000) != null;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.add_location_alt),
            title: Text(tour.waypoints.isEmpty ? 'Start here' : 'Add destination here'),
            onTap: () => Navigator.pop(ctx, 'append'),
          ),
          if (leg != null)
            ListTile(
              leading: const Icon(Icons.alt_route),
              title: const Text('Route via this point'),
              subtitle: Text('Between ${_wpName(leg)} and ${_wpName(leg + 1)}'),
              onTap: () => Navigator.pop(ctx, 'insert'),
            ),
          if (tour.waypoints.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.first_page),
              title: const Text('Make this the new start'),
              onTap: () => Navigator.pop(ctx, 'start'),
            ),
          if (sleepable)
            ListTile(
              leading: const Icon(Icons.bedtime),
              title: const Text('Sleep here'),
              subtitle: const Text('Private or wild camping'),
              onTap: () => Navigator.pop(ctx, 'sleep'),
            ),
          if (onRoute != null)
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('End a day here'),
              subtitle: const Text('Choose the place later'),
              onTap: () => Navigator.pop(ctx, 'endday'),
            ),
          ListTile(
            leading: const Icon(Icons.search),
            title: const Text('Find day stops nearby'),
            onTap: () => Navigator.pop(ctx, 'nearby'),
          ),
        ]),
      ),
    );
    switch (action) {
      case 'append':
        editor.addWaypoint(p);
      case 'insert':
        editor.insertWaypoint(leg!, p);
      case 'start':
        editor.addAsStart(p);
      case 'endday':
        editor.endDayAt(onRoute!.along);
      case 'sleep':
        await _sleepOnOwnPlace(p);
      case 'nearby':
        await _searchNearby(p);
    }
  }

  Future<void> _sleepOnOwnPlace(LatLng p) async {
    final place = await Navigator.push<PoiOnRoute>(
        context, MaterialPageRoute(builder: (_) => OwnPlaceScreen(editor: editor, initial: p)));
    if (place != null && mounted) await sleepAtWithProgress(context, editor, place);
  }

  Future<void> _searchNearby(LatLng p) async {
    final settings = context.read<AppState>().settings;
    final cats = await pickCategories(
        context, {settings.lookFor ?? PoiCategory.dayStops.first.id}, single: true);
    if (cats == null || !mounted) return;
    try {
      final found = await runWithProgress(
          context, 'Searching nearby…', () => pois.searchAround(p, 5000, cats));
      settings.lookFor = cats.first;
      if (mounted) showInfo(context, '${found.length} places found within 5 km.');
      map.move(p, 13);
    } catch (e) {
      if (mounted) showError(context, e.toString());
    }
  }

  Future<void> _waypointTapped(int i) async {
    final wp = tour.waypoints[i];
    final isEnd = i == 0 || i == tour.waypoints.length - 1;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(wp.name ?? 'Waypoint ${i + 1}'),
            subtitle: Text('${wp.position.latitude.toStringAsFixed(5)}, '
                '${wp.position.longitude.toStringAsFixed(5)}'),
          ),
          ListTile(
              leading: const Icon(Icons.edit),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(ctx, 'rename')),
          if (!isEnd)
            SwitchListTile(
              secondary: const Icon(Icons.bedtime),
              title: const Text('Overnight stop (end of day)'),
              value: wp.overnight,
              onChanged: (_) => Navigator.pop(ctx, 'overnight'),
            ),
          if (!isEnd && wp.overnight)
            ListTile(
                leading: const Icon(Icons.swap_horiz),
                title: Text(nightChosen(wp) ? 'Choose another place' : 'Choose a place'),
                onTap: () => Navigator.pop(ctx, 'choose')),
          ListTile(
              leading: const Icon(Icons.open_with),
              title: const Text('Move (tap new position)'),
              onTap: () => Navigator.pop(ctx, 'move')),
          ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Remove'),
              onTap: () => Navigator.pop(ctx, 'delete')),
        ]),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'rename':
        final n = await promptText(context, 'Name', initial: wp.name ?? '');
        if (n != null) editor.renameWaypoint(i, n);
      case 'overnight':
        editor.toggleOvernight(i);
      case 'choose':
        final s = tour.stages.where((s) => s.end.id == wp.id).firstOrNull;
        if (s != null) await chooseNight(context, editor, pois, s);
      case 'move':
        setState(() => _moving = i);
        showInfo(context, 'Tap the map at the new position.');
      case 'delete':
        editor.removeWaypoint(i);
    }
  }

  Future<void> _poiTapped(PoiOnRoute p) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => PoiDetails(
        poi: p.poi,
        onRoute: p,
        detour: p.offset > 40 ? DetourInfo(editor: editor, place: p) : null,
        actions: [
          if (p.poi.cat.isSleep)
            FilledButton.icon(
              icon: const Icon(Icons.bedtime),
              label: const Text('Sleep here'),
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(sleepAtWithProgress(context, editor, p));
              },
            ),
          OutlinedButton.icon(
            icon: const Icon(Icons.alt_route),
            label: const Text('Route via'),
            onPressed: () {
              Navigator.pop(ctx);
              final leg = editor.bestLeg(p.poi.position);
              if (leg != null) editor.insertWaypoint(leg, p.poi.position, name: p.poi.name);
            },
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- actions

  Future<void> _chooseProfile() async {
    var profile = tour.profile;
    var cycleRoutes = tour.cycleRoutes;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Routing'),
          content: SingleChildScrollView(
            child: RadioGroup<String>(
              groupValue: profile,
              onChanged: (v) => set(() => profile = v!),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final p in RoutingProfile.all)
                  RadioListTile<String>(
                    value: p.id,
                    title: Text(p.label),
                    subtitle: Text(p.description),
                  ),
                CycleRoutesTile(
                  value: cycleRoutes,
                  onChanged:
                      profile == 'trekking' ? (v) => set(() => cycleRoutes = v) : null,
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true), child: const Text('Recalculate')),
          ],
        ),
      ),
    );
    if (ok == true) editor.setProfile(profile, cycleRoutes);
  }

  Future<void> _changeOrder() async {
    final ids = await Navigator.push<List<String>>(
        context, MaterialPageRoute(builder: (_) => OrderScreen(tour: tour)));
    if (ids == null || !mounted) return;
    final lost = editor.setOrder(ids);
    if (lost > 0) {
      showInfo(context, 'Removed $lost ${lost == 1 ? 'end of a day' : 'ends of days'} without a '
          'place: the route changes there.');
    }
  }

  Future<void> _planNights() => Navigator.push<void>(
      context, MaterialPageRoute(builder: (_) => StayPlannerScreen(editor: editor, pois: pois)));

  Future<void> _downloadPois() async {
    final settings = context.read<AppState>().settings;
    final cats = await pickCategories(context, settings.poiCategories,
        title: 'Download places along the route');
    if (cats == null) return;
    settings.poiCategories = cats;
    await pois.download(editor.track, cats);
    if (pois.error != null && mounted) showError(context, pois.error!);
  }

  Future<void> _pickStartDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: tour.startDate ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
    );
    if (d != null) editor.setStartDate(d);
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'rename':
        final n = await promptText(context, 'Tour name', initial: tour.name);
        if (n != null) editor.renameTour(n);
      case 'profile':
        await _chooseProfile();
      case 'pois':
        await _downloadPois();
      case 'date':
        await _pickStartDate();
      case 'order':
        await _changeOrder();
      case 'reverse':
        editor.reverse();
      case 'gpx':
        await editor.save();
        if (mounted) await shareGpx(context, tour);
    }
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final stages = tour.stages;
    final lookFor = PoiCategory.byId(context.watch<Settings>().lookFor ?? '');
    return Scaffold(
      appBar: AppBar(
        title: GestureDetector(onTap: () => _menu('rename'), child: Text(tour.name)),
        actions: [
          IconButton(
            icon: const Icon(Icons.navigation),
            tooltip: 'Navigate',
            onPressed: tour.legs.isEmpty
                ? null
                : () async {
                    await editor.save();
                    if (!context.mounted) return;
                    Navigator.push(context,
                        MaterialPageRoute(
                            builder: (_) =>
                                NavigationScreen(tour: tour, editor: editor, pois: pois)));
                  },
          ),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              if (tour.waypoints.length > 2)
                const PopupMenuItem(value: 'order', child: Text('Change order')),
              ...const [
              PopupMenuItem(value: 'profile', child: Text('Routing profile')),
              PopupMenuItem(value: 'pois', child: Text('Download places for offline use')),
              PopupMenuItem(value: 'date', child: Text('Set start date')),
              PopupMenuItem(value: 'reverse', child: Text('Reverse direction')),
              PopupMenuItem(value: 'rename', child: Text('Rename')),
              PopupMenuItem(value: 'gpx', child: Text('Export GPX')),
              ],
            ],
          ),
        ],
      ),
      body: Stack(children: [
        BaseMap(
          controller: map,
          initialFit: _initialFit(),
          initialCenter: tour.waypoints.isNotEmpty
              ? tour.waypoints.first.position
              : const LatLng(48.5, 9.0),
          initialZoom: tour.waypoints.isNotEmpty ? 11 : 5,
          onTap: _onTap,
          onLongPress: _onLongPress,
          onPositionChanged: (cam, _) {
            final z = cam.zoom;
            final b = cam.visibleBounds;
            // Only POI markers depend on the camera, and only from zoom 11.
            if ((z >= 11) != (_zoom >= 11) || (z >= 11 && _visible != b)) {
              setState(() {
                _zoom = z;
                _visible = b;
              });
            }
          },
          layers: _layers(),
        ),
        Positioned(
          top: 8,
          left: 8,
          right: 8,
          child: _SearchBar(onPicked: (place) {
            map.move(place.position, 13);
            if (tour.waypoints.isEmpty) {
              editor.addWaypoint(place.position, name: place.name);
            } else {
              _askAddPlace(place.position, place.name);
            }
          }),
        ),
        if (tour.waypoints.isEmpty)
          const Positioned(
            top: 72,
            left: 16,
            right: 16,
            child: Card(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text('Search a place or long-press the map to set the start.'),
              ),
            ),
          ),
        if (lookFor != null)
          Positioned(
            left: 12,
            top: 72,
            child: InputChip(
              avatar: Icon(lookFor.icon, size: 18, color: lookFor.color),
              label: Text(lookFor.label),
              deleteButtonTooltipMessage: 'Hide',
              onDeleted: () => context.read<Settings>().lookFor = null,
            ),
          ),
        Positioned(
          right: 12,
          top: 72,
          child: Column(children: [
            FloatingActionButton.small(
              heroTag: 'fit',
              tooltip: 'Show whole tour',
              onPressed: _fitTour,
              child: const Icon(Icons.fit_screen),
            ),
          ]),
        ),
        DraggableScrollableSheet(
          initialChildSize: 0.34,
          minChildSize: 0.12,
          maxChildSize: 0.85,
          builder: (ctx, scroll) => Material(
            elevation: 8,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
            child: ListView(
              controller: scroll,
              padding: EdgeInsets.zero,
              children: [
                const SheetHandle(),
                _Summary(editor: editor, pois: pois, onRetry: (i) => editor.retryLeg(i)),
                ..._legProblems(),
                if (stages.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Add a start and a destination, then the places you want to '
                        'visit or the ways the route should take.'),
                  )
                else ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SegmentedButton<_Tab>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: _Tab.days, label: Text('Days')),
                        ButtonSegment(value: _Tab.routes, label: Text('Routes')),
                        ButtonSegment(value: _Tab.dayStops, label: Text('Day stops')),
                      ],
                      selected: {_tab},
                      onSelectionChanged: (v) => setState(() => _tab = v.first),
                    ),
                  ),
                  ...switch (_tab) {
                    _Tab.days => _daysTab(stages),
                    _Tab.routes => _routesTab(),
                    _Tab.dayStops => [
                        PlaceFinder(
                          track: editor.track,
                          pois: pois,
                          from: 0,
                          to: editor.track.length,
                          origin: 0,
                          onTap: _poiTapped,
                          onSearch: _searchPlaces,
                        ),
                      ],
                  },
                ],
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ]),
    );
  }

  List<Widget> _daysTab(List<Stage> stages) => [
        for (final s in stages) ...[
          _StageTile(tour: tour, stage: s, open: () => _openStage(s)),
          if (s.end.overnight)
            NightTile(
              stage: s,
              onOpen: () => showNight(context, editor, pois, s,
                  onShow: () => map.move(s.end.position, 14)),
              onChoose: () => chooseNight(context, editor, pois, s),
            ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: FilledButton.tonalIcon(
            icon: const Icon(Icons.bedtime),
            label: const Text('Plan nights'),
            onPressed: tour.isComplete ? _planNights : null,
          ),
        ),
        if (tour.waypoints.length > 2)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: FilledButton.tonalIcon(
              icon: const Icon(Icons.swap_vert),
              label: const Text('Change order'),
              onPressed: _changeOrder,
            ),
          ),
      ];

  List<Widget> _routesTab() {
    final sections = editor.sections;
    final signed = sections.where((s) => s.sign != null).fold(0.0, (d, s) => d + s.length);
    return [
      if (editor.lookingUpSigns)
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(children: [
            SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 8),
            Text('Looking up signposted routes…'),
          ]),
        )
      else if (editor.signError != null)
        ListTile(
          leading: const Icon(Icons.cloud_off),
          title: const Text('Signposted routes could not be loaded completely.'),
          trailing: TextButton(onPressed: editor.lookUpSigns, child: const Text('Retry')),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text('${formatDistance(signed)} of ${formatDistance(tour.distance)} '
            'on signposted routes'),
      ),
      for (final s in sections)
        SectionTile(s, onTap: () {
          final t = editor.track;
          fitTo(
              map,
              [
                t.pointAt(s.from),
                for (var i = 0; i < t.points.length; i++)
                  if (t.cumulative[i] > s.from && t.cumulative[i] < s.to) t.points[i],
                t.pointAt(s.to),
              ],
              padding: const EdgeInsets.fromLTRB(40, 100, 40, 260));
        }),
    ];
  }

  Future<void> _searchPlaces() async {
    final cat = context.read<AppState>().settings.lookFor;
    if (cat == null) return;
    await pois.download(editor.track, {cat});
  }

  CameraFit? _initialFit() {
    if (tour.waypoints.length < 2) return null;
    final pts = tour.legs.whereType<Leg>().isEmpty
        ? [for (final w in tour.waypoints) w.position]
        : () {
            final b = GeoBounds.of(editor.track.points);
            return [LatLng(b.south, b.west), LatLng(b.north, b.east)];
          }();
    return CameraFit.coordinates(
        coordinates: pts, padding: const EdgeInsets.fromLTRB(40, 100, 40, 260));
  }

  Iterable<Widget> _legProblems() sync* {
    for (var i = 0; i < tour.legs.length; i++) {
      final err = editor.legError(i);
      if (err == null) continue;
      yield ListTile(
        leading: const Icon(Icons.error_outline, color: Colors.red),
        title: Text('Leg ${i + 1} could not be routed'),
        subtitle: Text(err),
        trailing: Wrap(children: [
          IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Retry',
              onPressed: () => editor.retryLeg(i)),
          IconButton(
              icon: const Icon(Icons.horizontal_rule),
              tooltip: 'Use straight line',
              onPressed: () => editor.useStraightLine(i)),
        ]),
      );
    }
  }

  Future<void> _askAddPlace(LatLng p, String name) async {
    final leg = editor.bestLeg(p);
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(name)),
          ListTile(
              leading: const Icon(Icons.add_location_alt),
              title: const Text('Add as destination'),
              onTap: () => Navigator.pop(ctx, 'append')),
          if (leg != null)
            ListTile(
                leading: const Icon(Icons.alt_route),
                title: const Text('Route via this place'),
                onTap: () => Navigator.pop(ctx, 'insert')),
          ListTile(
              leading: const Icon(Icons.first_page),
              title: const Text('Make this the start'),
              onTap: () => Navigator.pop(ctx, 'start')),
        ]),
      ),
    );
    switch (v) {
      case 'append':
        editor.addWaypoint(p, name: name);
      case 'insert':
        editor.insertWaypoint(leg!, p, name: name);
      case 'start':
        editor.addAsStart(p, name: name);
    }
  }

  void _openStage(Stage s) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => StageScreen(editor: editor, pois: pois, stageNumber: s.number)),
    );
  }
}

class _Summary extends StatelessWidget {
  final TourEditor editor;
  final PoiManager pois;
  final ValueChanged<int> onRetry;

  const _Summary({required this.editor, required this.pois, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final t = editor.tour;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 16, children: [
          Text(formatDistance(t.distance), style: theme.textTheme.titleLarge),
          if (t.stages.isNotEmpty)
            Text('${t.dayCount} ${t.dayCount == 1 ? 'day' : 'days'}',
                style: theme.textTheme.titleLarge),
          if (t.ascent > 0) Text('↑ ${t.ascent.round()} m', style: theme.textTheme.titleLarge),
        ]),
        Text(RoutingProfile.byId(t.profile).label +
            (t.profile == 'trekking'
                ? switch (t.cycleRoutes) {
                    CycleRoutes.off => '',
                    CycleRoutes.any => ' · any signposted route',
                    CycleRoutes.long => ' · long signposted routes',
                  }
                : '')),
        if (editor.routing)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
              Expanded(
                child: Text([
                  'Routing… ${editor.missingLegs} ${editor.missingLegs == 1 ? 'leg' : 'legs'} left',
                  if (editor.legProgress != null)
                    'long leg ${(editor.legProgress! * 100).round()} %',
                ].join(' · ')),
              ),
            ]),
          ),
        if (pois.downloading)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              Expanded(child: LinearProgressIndicator(value: pois.progress)),
              const SizedBox(width: 8),
              Text('Places ${(pois.progress * 100).round()} %'),
              IconButton(icon: const Icon(Icons.close), onPressed: pois.cancel),
            ]),
          )
        else if (pois.count > 0)
          Text('${pois.count} places downloaded for offline use',
              style: theme.textTheme.bodySmall),
      ]),
    );
  }
}

class _StageTile extends StatelessWidget {
  final Tour tour;
  final Stage stage;
  final VoidCallback open;

  const _StageTile({required this.tour, required this.stage, required this.open});

  @override
  Widget build(BuildContext context) {
    final date = dayDate(tour, stage.number);
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: dayColor(stage.number),
        foregroundColor: Colors.white,
        child: Text('${stage.number}'),
      ),
      title: Text(stage.title),
      subtitle: Text([
        if (date.isNotEmpty) date,
        formatDistance(stage.distance),
        if (stage.ascent > 0) '↑ ${stage.ascent.round()} m',
        if (!stage.complete) 'not routed yet',
      ].join(' · ')),
      trailing: const Icon(Icons.chevron_right),
      onTap: open,
    );
  }
}

class _SearchBar extends StatelessWidget {
  final ValueChanged<PlaceResult> onPicked;

  const _SearchBar({required this.onPicked});

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          leading: const Icon(Icons.search),
          title: const Text('Search place'),
          onTap: () async {
            final r = await Navigator.push<PlaceResult>(
                context, MaterialPageRoute(builder: (_) => const PlaceSearchScreen()));
            if (r != null) onPicked(r);
          },
        ),
      );
}

enum _WpKind { start, via, end }

class _WaypointIcon extends StatelessWidget {
  final _WpKind kind;
  final bool highlighted;

  const _WaypointIcon({required this.kind, this.highlighted = false});

  @override
  Widget build(BuildContext context) {
    final (color, icon) = switch (kind) {
      _WpKind.start => (Colors.green.shade700, Icons.play_arrow),
      _WpKind.end => (Colors.red.shade700, Icons.flag),
      _WpKind.via => (Colors.blueGrey, Icons.circle),
    };
    final size = kind == _WpKind.via ? 20.0 : 30.0;
    return Center(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: highlighted ? Colors.orange : Colors.white, width: highlighted ? 4 : 2),
          boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black38)],
        ),
        child: kind == _WpKind.via ? null : Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }
}

/// Dialog for choosing POI categories; a [single] one is a day stop.
Future<Set<String>?> pickCategories(BuildContext context, Set<String> initial,
    {String title = 'What are you looking for?', bool single = false}) {
  final sel = {...initial};
  return showDialog<Set<String>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final (heading, cats) in [
              if (single)
                (null, PoiCategory.dayStops)
              else ...[
                ('Day stops', [for (final c in PoiCategory.all) if (!c.isSleep) c]),
                ('Nights', [for (final c in PoiCategory.all) if (c.isSleep) c]),
              ],
            ]) ...[
              if (heading != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(heading, style: Theme.of(ctx).textTheme.titleSmall),
                ),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final c in cats)
                  FilterChip(
                    avatar: Icon(c.icon, size: 18, color: c.color),
                    label: Text(c.label),
                    selected: sel.contains(c.id),
                    onSelected: (v) => set(() {
                      if (single) sel.clear();
                      v ? sel.add(c.id) : sel.remove(c.id);
                    }),
                  ),
              ]),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: sel.isEmpty ? null : () => Navigator.pop(ctx, sel),
              child: const Text('OK')),
        ],
      ),
    ),
  );
}
