import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../maps/geo_point.dart';
import '../providers.dart' show olaMapsServiceProvider;
import 'rider_location_provider.dart';

/// Holds the human-readable area name and raw coordinates for the
/// rider's current position.
@immutable
class LocationDisplay {
  const LocationDisplay({required this.position, this.areaName});

  final GeoPoint position;

  /// Reverse-geocoded area name from Ola Maps, e.g.
  /// "Bow Bazar, Kolkata, West Bengal".
  /// Null while the lookup is in progress or if it failed.
  final String? areaName;

  @override
  bool operator ==(Object other) =>
      other is LocationDisplay &&
      other.position == position &&
      other.areaName == areaName;

  @override
  int get hashCode => Object.hash(position, areaName);
}

/// Resolves the rider's current area through Bakaloo's Ola Maps proxy.
class LocationDisplayNotifier extends AsyncNotifier<LocationDisplay?> {
  static const _lookupInterval = Duration(seconds: 30);

  DateTime? _lastLookupAt;
  String? _areaName;

  @override
  LocationDisplay? build() {
    final notifier = ref.watch(riderLocationNotifierProvider);
    notifier.addListener(_onPositionChanged);
    ref.onDispose(() => notifier.removeListener(_onPositionChanged));
    final current = notifier.value;
    if (current == null) return null;
    scheduleMicrotask(() {
      if (ref.mounted) _onPositionChanged();
    });
    return LocationDisplay(position: current);
  }

  void _onPositionChanged() {
    final position = ref.read(riderLocationNotifierProvider).value;
    if (position == null) {
      _areaName = null;
      _lastLookupAt = null;
      state = const AsyncData(null);
      return;
    }
    state = AsyncData(LocationDisplay(position: position, areaName: _areaName));
    final now = DateTime.now();
    final last = _lastLookupAt;
    if (last != null && now.difference(last) < _lookupInterval) return;
    _lastLookupAt = now;
    unawaited(_lookup(position, now));
  }

  Future<void> _lookup(GeoPoint position, DateTime startedAt) async {
    String? area;
    try {
      area = await ref.read(olaMapsServiceProvider).reverseGeocode(position);
    } catch (_) {
      // Coordinates remain available if the street address cannot be resolved.
    }
    if (!ref.mounted || _lastLookupAt != startedAt) return;
    final latest = ref.read(riderLocationNotifierProvider).value;
    if (latest == null) return;
    _areaName = area;
    state = AsyncData(LocationDisplay(position: latest, areaName: area));
  }
}

/// Provider exposing the rider's current [LocationDisplay].
final AsyncNotifierProvider<LocationDisplayNotifier, LocationDisplay?>
locationDisplayProvider =
    AsyncNotifierProvider<LocationDisplayNotifier, LocationDisplay?>(
      LocationDisplayNotifier.new,
    );
