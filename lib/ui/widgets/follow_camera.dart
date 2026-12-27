import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';

/// Keeps the map on the rider's position and, in heading-up mode, turned to
/// the riding direction. Dragging the map pauses this for a while.
class FollowCamera {
  final MapController map;
  final VoidCallback onChanged;
  final AnimationController _anim;

  bool _ready = false;
  bool _following = true;
  int _fingers = 0;
  Timer? _resume;

  LatLng? _target;
  double? _heading;
  bool headingUp;

  LatLng? _fromPos;
  double _fromRot = 0, _toRot = 0;

  /// Vertical position on screen relative to the map center, in pixels.
  double offsetY = 0;

  static const resumeAfter = Duration(seconds: 15);
  static const double _defaultZoom = 15.5;

  FollowCamera({
    required this.map,
    required TickerProvider vsync,
    required this.onChanged,
    required this.headingUp,
  }) : _anim = AnimationController(vsync: vsync, duration: const Duration(milliseconds: 700)) {
    _anim.addListener(_tick);
  }

  bool get following => _following;

  void setHeadingUp(bool v) {
    headingUp = v;
    follow();
  }

  void ready() {
    _ready = true;
    _go();
  }

  /// New position and riding direction of the rider.
  void update(LatLng position, double? heading) {
    _target = position;
    _heading = heading;
    if (_following && _fingers == 0) _go();
  }

  void follow() {
    _resume?.cancel();
    _following = true;
    onChanged();
    if (_ready && _target != null && map.camera.zoom < 13) {
      map.move(map.camera.center, _defaultZoom);
    }
    _go();
  }

  /// Shows another place for a while.
  void look(LatLng p, {double zoom = 16}) {
    _pause(const Duration(seconds: 40));
    map.move(p, zoom);
  }

  void _pause(Duration d) {
    _anim.stop();
    final was = _following;
    _following = false;
    _resume?.cancel();
    _resume = Timer(d, follow);
    if (was) onChanged();
  }

  void pointerDown() {
    _fingers++;
    _anim.stop();
  }

  void pointerUp() {
    if (_fingers > 0) _fingers--;
    if (_fingers > 0) return;
    if (_following) {
      _go();
    } else {
      _pause(resumeAfter);
    }
  }

  /// Zooming keeps following; only dragging looks elsewhere.
  void onMapEvent(MapEvent e) {
    if (e.source == MapEventSource.dragStart || e.source == MapEventSource.onDrag) {
      _pause(resumeAfter);
    }
  }

  void _go() {
    final target = _target;
    if (!_ready || target == null) return;
    _fromPos = map.camera.center;
    _fromRot = map.camera.rotation;
    final want = headingUp ? -(_heading ?? -_fromRot) : 0.0;
    final turn = shortestTurn(_fromRot, want);
    // Small changes are GPS noise; ignoring them keeps the map calm.
    _toRot = headingUp && turn.abs() < 4 ? _fromRot : _fromRot + turn;
    if (haversine(_fromPos!, target) > 3000) {
      _apply(target, _toRot);
    } else {
      _startOffset = _screenOffset(target);
      _anim.forward(from: 0);
    }
  }

  Offset _startOffset = Offset.zero;

  /// Where [p] currently is on screen, relative to the map center.
  Offset _screenOffset(LatLng p) =>
      map.camera.latLngToScreenOffset(p) - map.camera.nonRotatedSize.center(Offset.zero);

  void _tick() {
    final target = _target;
    if (target == null || !_following) return;
    final t = Curves.easeOut.transform(_anim.value);
    _apply(target, _fromRot + (_toRot - _fromRot) * t,
        offset: Offset.lerp(_startOffset, Offset(0, offsetY), t)!);
  }

  void _apply(LatLng p, double rotation, {Offset? offset}) {
    map.rotate(rotation);
    map.move(p, map.camera.zoom, offset: offset ?? Offset(0, offsetY));
  }

  /// Turn from [from] to [to] in degrees (-180..180), modulo full circles.
  static double shortestTurn(double from, double to) => (to - from + 540) % 360 - 180;

  void dispose() {
    _resume?.cancel();
    _anim.dispose();
  }
}
