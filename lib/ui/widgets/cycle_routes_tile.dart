import 'package:flutter/material.dart';

import '../../models/tour.dart';

/// Lets the user choose how much routing favors signposted cycle routes.
class CycleRoutesTile extends StatelessWidget {
  final CycleRoutes value;

  /// Null if the routing profile doesn't support the choice.
  final ValueChanged<CycleRoutes>? onChanged;

  const CycleRoutesTile({super.key, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) => ListTile(
        title: const Text('Prefer signposted cycle routes'),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 8),
          SegmentedButton<CycleRoutes>(
            showSelectedIcon: false,
            segments: [
              for (final c in CycleRoutes.values) ButtonSegment(value: c, label: Text(c.label)),
            ],
            selected: {value},
            onSelectionChanged: onChanged == null ? null : (v) => onChanged!(v.first),
          ),
          const SizedBox(height: 8),
          Text(onChanged == null ? 'Touring profile only' : value.description),
        ]),
      );
}
