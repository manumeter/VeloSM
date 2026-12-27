import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../core/geo.dart';
import '../../core/route_sections.dart';
import '../../models/route_sign.dart';
import '../../state/app_state.dart';

/// Symbol of a signposted route as on its signs, or its number.
class SignBadge extends StatelessWidget {
  final RouteSign sign;
  final double size;

  const SignBadge(this.sign, {super.key, this.size = 36});

  @override
  Widget build(BuildContext context) {
    final id = sign.symbol;
    if (id == null) return _text();
    return FutureBuilder<String?>(
      future: context.read<AppState>().symbols.load(id),
      builder: (_, snap) => snap.data == null
          ? _text()
          : SizedBox(
              width: size,
              height: size,
              child: SvgPicture.string(snap.data!,
                  fit: BoxFit.contain, errorBuilder: (_, _, _) => _text()),
            ),
    );
  }

  Widget _text() => Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: switch (sign.group) {
            'INT' => const Color(0xFF003399),
            'NAT' => const Color(0xFFB71C1C),
            'REG' => const Color(0xFF1B5E20),
            _ => const Color(0xFF37474F),
          },
          borderRadius: BorderRadius.circular(6),
        ),
        child: FittedBox(
          child: Text(sign.badge,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        ),
      );
}

/// Badge for a stretch without signposted route.
class UnsignedBadge extends StatelessWidget {
  final bool known;
  final double size;

  const UnsignedBadge({super.key, this.known = true, this.size = 36});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: Icon(known ? Icons.more_horiz : Icons.question_mark,
            color: Theme.of(context).colorScheme.outline),
      );
}

String sectionTitle(RouteSection s) =>
    s.sign?.title ?? (s.known ? 'No signposted route' : 'Not looked up yet');

/// The routes a tour (or one day of it) follows, in riding order.
class SectionTile extends StatelessWidget {
  final RouteSection section;

  /// Distance the shown kilometers count from.
  final double origin;
  final VoidCallback? onTap;

  const SectionTile(this.section, {super.key, this.origin = 0, this.onTap});

  @override
  Widget build(BuildContext context) {
    final s = section;
    String km(double d) => ((d - origin) / 1000).toStringAsFixed(1);
    return ListTile(
      dense: true,
      leading: s.sign == null ? UnsignedBadge(known: s.known) : SignBadge(s.sign!),
      title: Text(sectionTitle(s),
          style: s.sign == null
              ? TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)
              : const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('km ${km(s.from)} – ${km(s.to)}'),
      trailing: Text(formatDistance(s.length)),
      onTap: onTap,
    );
  }
}

/// While riding: the route being followed, for how long, and what is next.
class SignBanner extends StatelessWidget {
  final List<RouteSection> ahead;
  final double along;

  const SignBanner({super.key, required this.ahead, required this.along});

  @override
  Widget build(BuildContext context) {
    if (ahead.isEmpty || !ahead.first.known) return const SizedBox.shrink();
    final now = ahead.first;
    final next = ahead.length > 1 ? ahead[1] : null;
    final theme = Theme.of(context);
    final left = formatDistance(now.to - along);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          now.sign == null ? const UnsignedBadge() : SignBadge(now.sign!, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(sectionTitle(now),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
              Text(next == null ? 'for $left, to the finish' : 'for $left, then',
                  style: theme.textTheme.bodySmall),
            ]),
          ),
          if (next != null) ...[
            const SizedBox(width: 8),
            if (next.sign != null)
              SignBadge(next.sign!, size: 28)
            else
              UnsignedBadge(size: 28, known: next.known),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 96),
              child: Text(next.sign == null ? 'no signs' : (next.sign!.ref ?? next.sign!.title),
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
            ),
          ],
        ]),
      ),
    );
  }
}
