import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../../models/poi.dart';
import '../../models/tour.dart';
import '../../state/poi_manager.dart';
import '../../state/tour_editor.dart';
import '../screens/stay_planner_screen.dart';

const nightColor = Color(0xFF283593);

/// A night without place or name only marks where a day ends.
bool nightChosen(Waypoint w) => w.poiId != null || w.name != null;

String nightName(Waypoint w) => w.name ?? 'No place chosen';

/// Square badge of an overnight stop; day stops are round and smaller.
class NightBadge extends StatelessWidget {
  final Waypoint night;
  final int? number;
  final double size;
  final bool highlighted;

  const NightBadge(this.night, {super.key, this.number, this.size = 40, this.highlighted = false});

  @override
  Widget build(BuildContext context) {
    final chosen = nightChosen(night);
    final kind = night.category == null ? null : PoiCategory.byId(night.category!);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          decoration: BoxDecoration(
            color: chosen ? nightColor : Colors.white,
            borderRadius: BorderRadius.circular(size * 0.28),
            border: Border.all(
                color: highlighted
                    ? Colors.orange
                    : chosen
                        ? Colors.white
                        : nightColor,
                width: highlighted ? 4 : 2.5),
            boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black45)],
          ),
          child: Center(
            child: Icon(kind?.icon ?? Icons.bedtime,
                color: chosen ? Colors.white : nightColor, size: size * 0.55),
          ),
        ),
        if (number != null)
          Positioned(
            right: -4,
            top: -4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              constraints: const BoxConstraints(minWidth: 16),
              decoration: BoxDecoration(
                  color: const Color(0xFFFFC21A), borderRadius: BorderRadius.circular(8)),
              child: Text('$number',
                  textAlign: TextAlign.center,
                  textScaler: TextScaler.noScaling,
                  style: const TextStyle(
                      color: Colors.black, fontSize: 11, fontWeight: FontWeight.bold)),
            ),
          ),
      ]),
    );
  }
}

/// Markers of all nights of [tour], numbered like the days they end.
List<Marker> nightMarkers(Tour tour, {void Function(Stage)? onTap}) => [
      for (final s in tour.stages)
        if (s.end.overnight)
          Marker(
            point: s.end.position,
            width: 40,
            height: 40,
            rotate: true,
            child: GestureDetector(
              onTap: onTap == null ? null : () => onTap(s),
              child: NightBadge(s.end, number: s.number),
            ),
          ),
    ];

/// The night at the end of a day, separating it from the next one.
class NightTile extends StatelessWidget {
  final Stage stage;
  final VoidCallback onOpen;
  final VoidCallback onChoose;

  const NightTile({super.key, required this.stage, required this.onOpen, required this.onChoose});

  @override
  Widget build(BuildContext context) {
    final night = stage.end;
    final chosen = nightChosen(night);
    return ListTile(
      dense: true,
      tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      contentPadding: const EdgeInsets.only(left: 20, right: 16),
      leading: NightBadge(night, size: 32),
      title: Text(nightName(night)),
      subtitle: Text('Night ${stage.number}'),
      trailing: chosen
          ? const Icon(Icons.more_horiz)
          : TextButton(onPressed: onChoose, child: const Text('Choose a place')),
      onTap: chosen ? onOpen : onChoose,
    );
  }
}

/// Opens the planner to choose (another) place for the night ending [stage].
Future<void> chooseNight(BuildContext context, TourEditor editor, PoiManager pois, Stage stage,
        {double? here}) =>
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            StayPlannerScreen(editor: editor, pois: pois, here: here, replace: stage.end.id),
      ),
    );

/// What can be done with a night that has a place.
Future<void> showNight(BuildContext context, TourEditor editor, PoiManager pois, Stage stage,
    {double? here, VoidCallback? onShow}) async {
  final night = stage.end;
  final action = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: NightBadge(night),
          title: Text(nightName(night)),
          subtitle: Text('Night ${stage.number}'),
        ),
        if (onShow != null)
          ListTile(
            leading: const Icon(Icons.center_focus_strong),
            title: const Text('Show on the map'),
            onTap: () => Navigator.pop(ctx, 'show'),
          ),
        ListTile(
          leading: const Icon(Icons.swap_horiz),
          title: const Text('Choose another place'),
          onTap: () => Navigator.pop(ctx, 'choose'),
        ),
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Remove this night'),
          subtitle: const Text('Joins the two days'),
          onTap: () => Navigator.pop(ctx, 'remove'),
        ),
      ]),
    ),
  );
  if (!context.mounted) return;
  switch (action) {
    case 'show':
      onShow?.call();
    case 'choose':
      unawaited(chooseNight(context, editor, pois, stage, here: here));
    case 'remove':
      final i = editor.tour.waypoints.indexWhere((w) => w.id == night.id);
      if (i >= 0) editor.toggleOvernight(i);
  }
}
