import 'dart:async';

import 'package:bakaloo_rider_app/core/location/location_lifecycle_manager.dart';
import 'package:bakaloo_rider_app/core/location/location_permission_service.dart';
import 'package:bakaloo_rider_app/core/location/location_permission_status.dart';
import 'package:bakaloo_rider_app/core/location/location_profile.dart';
import 'package:bakaloo_rider_app/core/location/location_service.dart';
import 'package:bakaloo_rider_app/core/maps/geo_point.dart';
import 'package:bakaloo_rider_app/core/realtime/socket_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import '../../helpers/fake_delivery_api.dart';
import '../../helpers/fake_socket_client.dart';

class _GrantedLocation extends LocationPermissionService {
  @override
  Future<LocationPermissionResult> ensureWhileInUse() async =>
      const LocationPermissionResult(
        service: LocationServiceState.enabled,
        permission: LocationPermissionState.granted,
      );
}

class _DeviceGps extends LocationService {
  final samples = StreamController<Position>.broadcast(sync: true);
  final profiles = <LocationProfile>[];
  final initialFix = Completer<Position?>();

  @override
  Stream<Position> getPositionStream(LocationProfile profile) {
    profiles.add(profile);
    return samples.stream;
  }

  @override
  Future<Position?> getCurrentPosition() => initialFix.future;
}

Position _fix(DateTime time, double accuracy) => Position(
  latitude: 22.57,
  longitude: 88.36,
  timestamp: time,
  accuracy: accuracy,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

void main() {
  test(
    'resumed delivery streams precise GPS and ignores inaccurate fixes',
    () async {
      final point = ValueNotifier<GeoPoint?>(null);
      final gps = _DeviceGps();
      final socket = FakeSocketClient(status: SocketStatus.connected);
      final manager = LocationLifecycleManager(
        riderLocationNotifier: point,
        locationService: gps,
        permissionService: _GrantedLocation(),
        socket: socket,
        deliveryApi: FakeDeliveryApi(),
      );
      addTearDown(() async {
        await manager.dispose();
        await gps.samples.close();
        await socket.dispose();
        point.dispose();
      });
      gps.initialFix.complete(null);

      await manager.ensureActiveDelivery(LocationProfile.inTransitToCustomer);
      expect(gps.profiles, [LocationProfile.inTransitToCustomer]);

      final now = DateTime.now();
      gps.samples.add(_fix(now.subtract(const Duration(minutes: 1)), 10));
      gps.samples.add(_fix(now, 250));
      expect(point.value, isNull);
      expect(socket.emittedEvents, isEmpty);

      gps.samples.add(_fix(now, 15));
      expect(point.value, const GeoPoint(22.57, 88.36));
      expect(socket.emittedEvents.single.event, 'rider:location');
    },
  );

  test(
    'a late one-shot fix cannot repopulate location after going offline',
    () async {
      final point = ValueNotifier<GeoPoint?>(null);
      final gps = _DeviceGps();
      final socket = FakeSocketClient(status: SocketStatus.connected);
      final manager = LocationLifecycleManager(
        riderLocationNotifier: point,
        locationService: gps,
        permissionService: _GrantedLocation(),
        socket: socket,
        deliveryApi: FakeDeliveryApi(),
      );
      addTearDown(() async {
        await manager.dispose();
        await gps.samples.close();
        await socket.dispose();
        point.dispose();
      });

      await manager.ensureActiveDelivery(LocationProfile.acceptedToStore);
      await manager.onWentOffline();
      gps.initialFix.complete(_fix(DateTime.now(), 10));
      await Future<void>.delayed(Duration.zero);

      expect(point.value, isNull);
      expect(socket.emittedEvents, isEmpty);
    },
  );
}
