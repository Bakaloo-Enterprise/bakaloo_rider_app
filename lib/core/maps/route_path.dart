import 'dart:math' as math;

import 'geo.dart';
import 'geo_point.dart';

class RouteMatch {
  const RouteMatch(
    this.position,
    this.offsetMeters,
    this.errorMeters,
    this.bearing,
  );

  final GeoPoint position;
  final double offsetMeters;
  final double errorMeters;
  final double bearing;
}

/// Measures and projects positions onto the current Ola route.
class RoutePath {
  RoutePath(this.points) {
    for (var i = 1; i < points.length; i++) {
      _offsets.add(
        _offsets.last + Geo.distanceMeters(points[i - 1], points[i]),
      );
    }
  }

  final List<GeoPoint> points;
  final List<double> _offsets = [0];
  double get length => _offsets.last;

  RouteMatch? project(
    GeoPoint fix, {
    required double withinMeters,
    double minOffset = 0,
    double maxOffset = double.infinity,
    double? preferredOffset,
    double? travelBearing,
  }) {
    RouteMatch? best;
    var bestCost = double.infinity;
    const metersPerDegree = 111195.0;
    final longitudeScale =
        metersPerDegree * math.cos(fix.latitude * math.pi / 180);
    for (var i = 1; i < points.length; i++) {
      if (_offsets[i] < minOffset || _offsets[i - 1] > maxOffset) continue;
      final a = points[i - 1];
      final b = points[i];
      final dx = (b.longitude - a.longitude) * longitudeScale;
      final dy = (b.latitude - a.latitude) * metersPerDegree;
      final squared = dx * dx + dy * dy;
      if (squared == 0) continue;
      final ax = (a.longitude - fix.longitude) * longitudeScale;
      final ay = (a.latitude - fix.latitude) * metersPerDegree;
      final t = (-(ax * dx + ay * dy) / squared).clamp(0.0, 1.0);
      final x = ax + dx * t;
      final y = ay + dy * t;
      final error = math.sqrt(x * x + y * y);
      final offset = _offsets[i - 1] + (_offsets[i] - _offsets[i - 1]) * t;
      if (error > withinMeters || offset < minOffset || offset > maxOffset)
        continue;

      final bearing = (math.atan2(dx, dy) * 180 / math.pi + 360) % 360;
      final difference = travelBearing == null
          ? 0.0
          : ((bearing - travelBearing + 540) % 360 - 180).abs();
      if (difference > 85) continue;
      final continuity = preferredOffset == null
          ? 0.0
          : math.min(12.0, (preferredOffset - offset).abs() * 0.04);
      final cost = error + continuity + difference / 15;
      if (cost >= bestCost) continue;
      bestCost = cost;
      best = RouteMatch(_interpolate(a, b, t), offset, error, bearing);
    }
    return best;
  }

  List<GeoPoint> remainingFrom(double offset) {
    return [
      pointAt(offset),
      for (var i = 1; i < points.length; i++)
        if (_offsets[i] > offset) points[i],
    ];
  }

  GeoPoint pointAt(double offset) {
    if (offset <= 0) return points.first;
    for (var i = 1; i < points.length; i++) {
      final span = _offsets[i] - _offsets[i - 1];
      if (offset <= _offsets[i] && span > 0) {
        return _interpolate(
          points[i - 1],
          points[i],
          (offset - _offsets[i - 1]) / span,
        );
      }
    }
    return points.last;
  }

  static GeoPoint _interpolate(GeoPoint a, GeoPoint b, double t) => GeoPoint(
    a.latitude + (b.latitude - a.latitude) * t,
    a.longitude + (b.longitude - a.longitude) * t,
  );
}
