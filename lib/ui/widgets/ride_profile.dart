import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/navigation.dart';
import '../../state/settings.dart';
import 'elevation_profile.dart';

/// Elevation profile while riding, with the rider's position and the
/// climb left in the part shown.
class RideProfile extends StatelessWidget {
  final NavigationController nav;

  const RideProfile({super.key, required this.nav});

  (double, double) _part(ProfileRange range) {
    final track = nav.track, stage = nav.currentStage;
    return switch (range) {
      ProfileRange.near => (
          math.max(0, nav.along - 1000),
          math.min(track.length, nav.along + 10000),
        ),
      ProfileRange.day when stage != null => (
          stage.startOffset,
          math.min(track.length, stage.startOffset + stage.distance),
        ),
      _ => (0, track.length),
    };
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final range = settings.profileRange;
    final (from, to) = _part(range);
    final data = nav.track.profile(from: from, to: to);
    final theme = Theme.of(context);
    final climb = nav.track.ascentBetween(nav.along, to).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('↑ $climb m left', style: theme.textTheme.titleSmall)),
          for (final r in ProfileRange.values)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: ChoiceChip(
                label: Text(r.label),
                selected: r == range,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => settings.profileRange = r,
              ),
            ),
        ]),
        ElevationProfile(data: data, marker: nav.along, origin: nav.along, height: 180),
      ]),
    );
  }
}
