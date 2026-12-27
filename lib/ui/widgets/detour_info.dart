import 'package:flutter/material.dart';

import '../../core/geo.dart';
import '../../core/stage_planner.dart';
import '../../models/poi.dart';
import '../../state/tour_editor.dart';

/// Calculates and shows what visiting a place really costs.
class DetourInfo extends StatefulWidget {
  final TourEditor editor;
  final PoiOnRoute place;

  const DetourInfo({super.key, required this.editor, required this.place});

  @override
  State<DetourInfo> createState() => _DetourInfoState();
}

class _DetourInfoState extends State<DetourInfo> {
  late final Future<DetourPlan> _plan = widget.editor.detours.plan(
      widget.editor.track, widget.place.poi.position, widget.place.along, widget.place.offset,
      profile: widget.editor.tour.profile, stick: widget.editor.tour.stickToCycleRoutes);

  @override
  Widget build(BuildContext context) => FutureBuilder<DetourPlan>(
        future: _plan,
        builder: (_, snap) {
          final p = snap.data;
          final String text;
          if (p != null) {
            text = 'Detour: ${formatDistance(p.extraDistance)}, '
                '↑ ${p.extraAscent(widget.editor.track).round()} m';
          } else if (snap.hasError) {
            text = 'Detour: ≈ ${formatDistance(widget.place.detour)} (estimate)';
          } else {
            text = 'Detour: ≈ ${formatDistance(widget.place.detour)}, calculating…';
          }
          return Text(text, style: Theme.of(context).textTheme.titleSmall);
        },
      );
}
