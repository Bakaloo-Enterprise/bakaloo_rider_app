import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../maps/geo_point.dart';
import '../realtime/socket_client.dart';
import '../../features/delivery/data/delivery_api.dart';
import 'location_permission_service.dart';
import 'location_profile.dart';
import 'location_service.dart';
import 'rider_location_provider.dart';

/// Manages the full rider location lifecycle:
///
/// 1. Requests permission when needed.
/// 2. Starts / stops the GPS stream based on online state.
/// 3. Writes every GPS fix into [riderLocationNotifier] so the map
///    marker updates in real time on any screen.
/// 4. Uploads every fix to the backend via socket (primary) or REST
///    (fallback) — no manual `adb geo fix` needed.
///
/// Call [onWentOnline] when the rider goes online and [onWentOffline]
/// when they go offline. The manager handles everything else.
class LocationLifecycleManager {
  LocationLifecycleManager({
    required ValueNotifier<GeoPoint?> riderLocationNotifier,
    required LocationService locationService,
    required LocationPermissionService permissionService,
    required SocketClient socket,
    required DeliveryApi deliveryApi,
    ValueNotifier<RiderGpsFix?>? navigationFix,
  }) : _notifier = riderLocationNotifier,
       _locationService = locationService,
       _permissionService = permissionService,
       _socket = socket,
       _deliveryApi = deliveryApi,
       _navigationFix = navigationFix;

  final ValueNotifier<GeoPoint?> _notifier;
  final LocationService _locationService;
  final LocationPermissionService _permissionService;
  final SocketClient _socket;
  final DeliveryApi _deliveryApi;
  final ValueNotifier<RiderGpsFix?>? _navigationFix;

  StreamSubscription<Position>? _subscription;
  LocationProfile _currentProfile = LocationProfile.offline;
  bool _isOnline = false;
  int _profileRequest = 0;
  DateTime? _latestFixAt;
  double? _latestAccuracy;

  // Throttle: don't upload more than once every 5 seconds.
  DateTime? _lastUploadAt;
  static const _maxDeliveryAccuracyMeters = 80.0;
  static const Duration _minUploadInterval = Duration(seconds: 5);

  // ---------------------------------------------------------------------------
  // Public API
  // ---------------------------------------------------------------------------

  /// Whether the GPS stream is currently active.
  bool get isStreaming => _subscription != null;

  /// Called when the rider taps "Go online". Requests permission if
  /// needed, then starts the GPS stream.
  Future<void> onWentOnline() async {
    await ensureRunningIfOnline(isOnline: true);
  }

  /// Called when the rider taps "Go offline". Stops the GPS stream.
  Future<void> onWentOffline() async {
    _isOnline = false;
    await _stop();
  }

  /// Uses high-accuracy GPS for the current delivery, including resumed orders.
  Future<void> ensureActiveDelivery(LocationProfile profile) async {
    _isOnline = true;
    if (_currentProfile == profile && isStreaming) return;
    if (isStreaming) {
      await _switchProfile(profile);
    } else {
      await _ensurePermissionAndStart(profile);
    }
  }

  /// Called when a delivery completes or is cancelled.
  Future<void> onDeliveryEnded() async {
    if (!_isOnline) return;
    if (isStreaming) {
      await _switchProfile(LocationProfile.waitingOnline);
    } else {
      await _ensurePermissionAndStart(LocationProfile.waitingOnline);
    }
  }

  /// Called from the map screen / home screen on mount to ensure the
  /// stream is running if the rider is already online (e.g. after a
  /// hot restart or app resume, or a fresh login on a device the
  /// backend already believes is online — same account, different
  /// phone). Returns `true` once the GPS stream is confirmed running,
  /// `false` when it couldn't start (missing permission/service) so the
  /// caller can prompt the rider instead of silently leaving their live
  /// location stuck on whatever the last device reported.
  Future<bool> ensureRunningIfOnline({bool isOnline = false}) async {
    if (!isOnline) return false;
    _isOnline = true;
    if (isStreaming) return true;
    return _ensurePermissionAndStart(
      _currentProfile == LocationProfile.offline
          ? LocationProfile.waitingOnline
          : _currentProfile,
    );
  }

  Future<void> dispose() async {
    await _stop();
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  Future<bool> _ensurePermissionAndStart(LocationProfile profile) async {
    final request = ++_profileRequest;
    _currentProfile = profile;
    final result = await _permissionService.ensureWhileInUse();
    if (!result.canUseLocation || request != _profileRequest) return false;

    // Start streaming immediately so a one-shot fix cannot delay tracking.
    await _startStream(profile, request);
    if (request != _profileRequest) return false;
    unawaited(_seedPosition(request));
    return true;
  }

  Future<void> _seedPosition(int request) async {
    final seed = await _locationService.getCurrentPosition();
    if (seed != null && request == _profileRequest) _publish(seed);
  }

  Future<void> _startStream(LocationProfile profile, int request) async {
    await _subscription?.cancel();
    if (request != _profileRequest) return;
    _currentProfile = profile;
    _subscription = _locationService
        .getPositionStream(profile)
        .listen(
          (position) {
            if (request == _profileRequest) _publish(position);
          },
          onError: (Object error) {
            debugPrint('[LocationLifecycleManager] stream error: $error');
          },
        );
  }

  Future<void> _switchProfile(LocationProfile profile) async {
    if (_currentProfile == profile) return;
    final request = ++_profileRequest;
    if (profile.config.accuracy == LocationAccuracyTier.high &&
        (_latestAccuracy ?? double.infinity) > _maxDeliveryAccuracyMeters) {
      _navigationFix?.value = null;
      _notifier.value = null;
    }
    await _startStream(profile, request);
    if (request == _profileRequest) unawaited(_seedPosition(request));
  }

  Future<void> _stop() async {
    _profileRequest++;
    _currentProfile = LocationProfile.offline;
    _latestFixAt = null;
    _latestAccuracy = null;
    _lastUploadAt = null;
    _navigationFix?.value = null;
    _notifier.value = null;
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
  }

  void _publish(Position p) {
    final point = GeoPoint(p.latitude, p.longitude);
    final now = DateTime.now();
    final active = _currentProfile.config.accuracy == LocationAccuracyTier.high;
    final latest = _latestFixAt;
    if (!point.isValid ||
        !p.accuracy.isFinite ||
        p.accuracy < 0 ||
        (active && p.accuracy > _maxDeliveryAccuracyMeters) ||
        now.difference(p.timestamp) > const Duration(seconds: 45) ||
        (latest != null && !p.timestamp.isAfter(latest))) {
      return;
    }
    _latestFixAt = p.timestamp;
    _latestAccuracy = p.accuracy;
    final reliableCourse =
        p.speed >= 2 &&
        p.heading.isFinite &&
        p.heading >= 0 &&
        p.heading < 360 &&
        p.headingAccuracy > 0 &&
        p.headingAccuracy <= 45;
    _navigationFix?.value = RiderGpsFix(
      position: point,
      accuracyMeters: p.accuracy,
      timestamp: p.timestamp,
      travelBearing: reliableCourse ? p.heading : null,
    );
    _notifier.value = point;

    // Upload to backend (throttled).
    final DateTime? last = _lastUploadAt;
    if (last != null && now.difference(last) < _minUploadInterval) return;
    _lastUploadAt = now;
    unawaited(_upload(p));
  }

  Future<void> _upload(Position p) async {
    // Socket primary transport.
    if (_socket.status == SocketStatus.connected) {
      _socket.emit('rider:location', <String, dynamic>{
        'latitude': p.latitude,
        'longitude': p.longitude,
      });
      return;
    }
    // REST fallback.
    try {
      await _deliveryApi.updateLocation(p.latitude, p.longitude);
    } catch (_) {
      // Best-effort — swallow upload errors.
    }
  }
}
