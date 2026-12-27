import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/geo.dart';
import '../../core/route_track.dart';
import '../../models/poi.dart';
import '../../state/poi_manager.dart';
import '../../state/settings.dart';
import 'poi_widgets.dart';

/// Drop-down for the one kind of day stop to look for.
class LookForField extends StatelessWidget {
  final VoidCallback? onChanged;

  const LookForField({super.key, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final field = DropdownButtonFormField<String?>(
      key: ValueKey(settings.lookFor),
      initialValue: settings.lookFor,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Look for',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        const DropdownMenuItem(child: Text('Nothing')),
        for (final c in PoiCategory.dayStops)
          DropdownMenuItem(
            value: c.id,
            child: Row(children: [
              Icon(c.icon, size: 20, color: c.color),
              const SizedBox(width: 12),
              Expanded(child: Text(c.label, overflow: TextOverflow.ellipsis)),
            ]),
          ),
      ],
      onChanged: (v) {
        settings.lookFor = v;
        onChanged?.call();
      },
    );
    if (settings.lookFor == null) return field;
    return Row(children: [
      Expanded(child: field),
      // The menu opens at the chosen kind, with 'Nothing' often out of view.
      IconButton(
        icon: const Icon(Icons.close),
        tooltip: 'Hide',
        onPressed: () {
          settings.lookFor = null;
          onChanged?.call();
        },
      ),
    ]);
  }
}

/// Shows on a map which kind of day stop is looked for, and hides it.
class LookForChip extends StatelessWidget {
  final VoidCallback? onHidden;

  const LookForChip({super.key, this.onHidden});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    final kind = PoiCategory.byId(settings.lookFor ?? '');
    if (kind == null) return const SizedBox.shrink();
    return InputChip(
      avatar: Icon(kind.icon, size: 18, color: kind.color),
      label: Text(kind.label),
      deleteButtonTooltipMessage: 'Hide',
      onDeleted: () {
        settings.lookFor = null;
        onHidden?.call();
      },
    );
  }
}

/// "↑ 320 m · on route" / "↑ 320 m · ≈ 1.2 km detour (450 m off route)"
String placeFacts(RouteTrack track, PoiOnRoute p, double origin) => [
      if (p.along > origin) '↑ ${track.ascentBetween(origin, p.along).round()} m',
      if (p.offset < 30)
        'on route'
      else
        '≈ ${formatDistance(p.detour)} detour (${formatDistance(p.offset)} off route)',
    ].join(' · ');

/// Lists the day stops of the chosen kind between [from] and [to]: distance
/// and climb from [origin], and the detour each one means.
class PlaceFinder extends StatelessWidget {
  final RouteTrack track;
  final PoiManager pois;
  final double from;
  final double to;
  final double origin;
  final ValueChanged<PoiOnRoute> onTap;
  final VoidCallback onSearch;
  final int limit;

  /// Where the night at [to] is spent, if there is one.
  final String? night;

  const PlaceFinder({
    super.key,
    required this.track,
    required this.pois,
    required this.from,
    required this.to,
    required this.origin,
    required this.onTap,
    required this.onSearch,
    this.limit = 100,
    this.night,
  });

  @override
  Widget build(BuildContext context) {
    final cat = context.watch<Settings>().lookFor;
    final found = [
      if (cat != null)
        for (final p in pois.placed(track))
          if (p.poi.category == cat && p.along >= from - 50 && p.along <= to + 50) p,
    ];
    final complete = cat == null || pois.covered(track, {cat}, from: from, to: to);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: LookForField(onChanged: onSearch),
      ),
      if (pois.downloading)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: LinearProgressIndicator(value: pois.progress == 0 ? null : pois.progress),
        )
      else if (!complete)
        ListTile(
          dense: true,
          leading: Icon(pois.error == null ? Icons.search : Icons.cloud_off),
          title: Text(pois.error == null
              ? 'Not searched completely yet'
              : 'The search failed. Showing what is stored on the device.'),
          trailing: TextButton(
              onPressed: onSearch, child: Text(pois.error == null ? 'Search' : 'Retry')),
        )
      else if (cat != null && found.isEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(night == null
              ? 'None along the next ${formatDistance(to - from)}.'
              : 'None before $night.'),
        ),
      if (night != null && complete && found.length > 1)
        ListTile(
          dense: true,
          tileColor: Theme.of(context).colorScheme.surfaceContainerHighest,
          leading: const Icon(Icons.last_page),
          title: Text('Last one before $night'),
          subtitle: Text(found.last.poi.name),
          trailing: Text(formatDistance(found.last.along - origin),
              style: Theme.of(context).textTheme.titleSmall),
          onTap: () => onTap(found.last),
        ),
      for (final p in found.take(limit))
        ListTile(
          dense: true,
          leading: PoiBadge(p.poi.cat, size: 30),
          title: Text(p.poi.name),
          subtitle: Text(placeFacts(track, p, origin)),
          trailing: Text(
              (p.along - origin).abs() < 50 ? 'here' : formatDistance(p.along - origin),
              style: Theme.of(context).textTheme.titleSmall),
          onTap: () => onTap(p),
        ),
      if (found.length > limit)
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text('${found.length - limit} more further on', textAlign: TextAlign.center),
        ),
    ]);
  }
}
