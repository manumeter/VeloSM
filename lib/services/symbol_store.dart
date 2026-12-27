import 'dart:io';

import 'http.dart';
import 'waymarked_service.dart';

/// Route symbols (SVG), kept on the device so they are available offline.
class SymbolStore {
  final Http http;
  final Directory root;
  final Map<String, Future<String?>> _cache = {};

  SymbolStore(this.http, this.root);

  /// SVG source of a symbol, or null if it can't be loaded.
  Future<String?> load(String id) => _cache[id] ??= _load(id).then((svg) {
        if (svg == null) _cache.remove(id)?.ignore();
        return svg;
      });

  Future<String?> _load(String id) async {
    final file = File('${root.path}/symbols/${id.replaceAll(RegExp(r'[^\w-]'), '_')}.svg');
    try {
      if (await file.exists()) return await file.readAsString();
      final svg = await http.get(Uri.parse(
          '${WaymarkedService.base}/symbols/id/${Uri.encodeComponent(id)}.svg'));
      if (!svg.contains('<svg')) return null;
      await file.parent.create(recursive: true);
      await file.writeAsString(svg);
      return svg;
    } catch (_) {
      return null; // The badge falls back to the route number.
    }
  }
}
