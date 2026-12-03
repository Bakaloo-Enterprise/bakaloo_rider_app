import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:bakaloo_rider_app/core/maps/geo_point.dart';
import 'package:bakaloo_rider_app/core/location/rider_location_provider.dart';
import 'package:bakaloo_rider_app/core/maps/ola_maps_service.dart';
import 'package:bakaloo_rider_app/features/delivery/application/active_delivery_map_controller.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/assignment_status.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_address.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_item.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_order.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/store_info.dart';

import '../../helpers/fake_ola_routes.dart';

DeliveryOrder _order({
  required AssignmentStatus status,
  String orderId = 'order-1',
  bool quickDeliverySelected = false,
  double? storeLat,
  double? storeLng,
  double? customerLat,
  double? customerLng,
}) {
  return DeliveryOrder(
    orderId: orderId,
    orderNumber: orderId,
    assignmentStatus: status,
    totalAmount: 100,
    paymentMethod: 'COD',
    riderEarning: 50,
    estimatedDuration: 12,
    quickDeliverySelected: quickDeliverySelected,
    customerAddress: DeliveryAddress(
      name: 'Customer',
      address: 'Drop addr',
      lat: customerLat,
      lng: customerLng,
    ),
    storeAddress: DeliveryAddress(
      name: 'Store',
      address: 'Pickup addr',
      lat: storeLat,
      lng: storeLng,
    ),
    items: const <DeliveryItem>[],
  );
}

ActiveDeliveryMapController _newController() {
  final controller = ActiveDeliveryMapController(routeLookup: fakeOlaRoute);
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  test(
    'ignores late pickup directions after switching to the customer',
    () async {
      final pickup = Completer<OlaRoute?>();
      final customer = Completer<OlaRoute?>();
      final controller = ActiveDeliveryMapController(
        routeLookup: (_, destination) =>
            destination.latitude == 12.97 ? pickup.future : customer.future,
      );
      addTearDown(controller.dispose);
      const rider = GeoPoint(12.95, 77.60);
      const store = GeoPoint(12.97, 77.59);
      const drop = GeoPoint(12.93, 77.62);
      controller.updateRiderPosition(rider);

      controller.applyOrder(
        _order(
          status: AssignmentStatus.accepted,
          storeLat: store.latitude,
          storeLng: store.longitude,
        ),
        null,
      );
      controller.applyOrder(
        _order(
          status: AssignmentStatus.inTransit,
          customerLat: drop.latitude,
          customerLng: drop.longitude,
        ),
        null,
      );

      expect(controller.routeLines, isEmpty);
      expect(controller.distanceMeters, isNull);
      customer.complete(
        const OlaRoute(
          points: [rider, drop],
          distanceMeters: 4200,
          durationSeconds: 481,
        ),
      );
      pickup.complete(
        const OlaRoute(
          points: [rider, store],
          distanceMeters: 2900,
          durationSeconds: 315,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.routeLines.single.last, drop);
      expect(controller.distanceMeters, 4200);
      expect(controller.etaMinutes, 9);
    },
  );

  test(
    'unavailable directions leave road geometry and estimates empty',
    () async {
      final controller = ActiveDeliveryMapController(
        routeLookup: (_, _) async => null,
      );
      addTearDown(controller.dispose);
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
      controller.applyOrder(
        _order(
          status: AssignmentStatus.accepted,
          storeLat: 12.97,
          storeLng: 77.59,
        ),
        null,
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.routeLines, isEmpty);
      expect(controller.distanceMeters, isNull);
      expect(controller.etaMinutes, isNull);
      expect(controller.routeUnavailable, isTrue);
    },
  );

  test(
    'Rider Mode aligns a near-road fix, points to the real next turn and follows progress',
    () async {
      const start = GeoPoint(22.5700, 88.3600);
      const turn = GeoPoint(22.5710, 88.3600);
      const end = GeoPoint(22.5710, 88.3590);
      final controller = ActiveDeliveryMapController(
        routeLookup: (_, __) async => const OlaRoute(
          points: [start, turn, end],
          distanceMeters: 220,
          durationSeconds: 60,
          steps: [
            OlaRouteStep(
              position: turn,
              instruction: 'Turn left onto the main road',
              maneuver: 'turn-left',
              offsetMeters: 115,
            ),
            OlaRouteStep(
              position: end,
              instruction: 'Destination on the left',
              maneuver: 'arrive-left',
              offsetMeters: 220,
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      controller.applyOrder(
        _order(
          status: AssignmentStatus.inTransit,
          customerLat: end.latitude,
          customerLng: end.longitude,
        ),
        null,
      );
      controller.setRiderMode(true);
      const noisy = GeoPoint(22.5704, 88.36017);
      controller.updateGps(
        RiderGpsFix(
          position: noisy,
          accuracyMeters: 18,
          timestamp: DateTime.now(),
          travelBearing: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.riderPosition, noisy);
      expect(
        controller.markers['rider']!.position.longitude,
        closeTo(88.36, 1e-7),
      );
      expect(controller.markers['rider']!.bearing, closeTo(0, 1e-7));
      expect(
        controller.routeLines.single.first,
        controller.markers['rider']!.position,
      );
      expect(controller.nextTurn?.step.maneuver, 'turn-left');
      expect(controller.nextTurn?.distanceMeters, inInclusiveRange(55, 85));
      expect(
        controller.markers['maneuver']!.position.latitude,
        closeTo(turn.latitude, 1e-7),
      );

      controller.updateGps(
        RiderGpsFix(
          position: const GeoPoint(22.57102, 88.35978),
          accuracyMeters: 8,
          timestamp: DateTime.now(),
          travelBearing: 270,
        ),
      );
      expect(controller.nextTurn?.step.maneuver, 'arrive-left');
      expect(controller.routeBearing, closeTo(270, 0.1));
    },
  );

  test(
    'an off-route or inaccurate fix stays at the raw GPS location without turn commands',
    () async {
      const raw = GeoPoint(22.5703, 88.3611);
      const end = GeoPoint(22.5710, 88.3600);
      final controller = ActiveDeliveryMapController(
        routeLookup: (_, __) async => const OlaRoute(
          points: [GeoPoint(22.57, 88.36), end],
          distanceMeters: 120,
          durationSeconds: 25,
          steps: [
            OlaRouteStep(
              position: end,
              instruction: 'Turn left',
              maneuver: 'turn-left',
              offsetMeters: 120,
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      controller.applyOrder(
        _order(
          status: AssignmentStatus.inTransit,
          customerLat: end.latitude,
          customerLng: end.longitude,
        ),
        null,
      );
      controller.setRiderMode(true);
      controller.updateGps(
        RiderGpsFix(
          position: raw,
          accuracyMeters: 14,
          timestamp: DateTime.now(),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.markers['rider']!.id, 'gps');
      expect(controller.markers['rider']!.position, raw);
      expect(controller.routeBearing, isNull);
      expect(controller.nextTurn, isNull);

      const uncertain = GeoPoint(22.5703, 88.36);
      controller.updateGps(
        RiderGpsFix(
          position: uncertain,
          accuracyMeters: 62,
          timestamp: DateTime.now(),
        ),
      );
      expect(controller.hasReliableGps, isFalse);
      expect(controller.isOnRoute, isFalse);
      expect(controller.markers['rider']!.position, uncertain);
      expect(controller.nextTurn, isNull);
    },
  );

  group('ActiveDeliveryMapController.applyOrder', () {
    test('ACCEPTED phase produces a polyline rider→store (R12.2)', () async {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
      controller.applyOrder(
        _order(
          status: AssignmentStatus.accepted,
          storeLat: 12.97,
          storeLng: 77.59,
          customerLat: 12.93,
          customerLng: 77.62,
        ),
        null,
      );

      await Future<void>.delayed(Duration.zero);
      expect(controller.phase, LocationPhase.toStore);
      expect(controller.routeLines, isNotEmpty);
      final List<GeoPoint> route = controller.routeLines.last;
      expect(route.first.latitude, 12.95);
      expect(route.first.longitude, 77.60);
      expect(route.last.latitude, 12.97);
      expect(route.last.longitude, 77.59);
    });

    test(
      'IN_TRANSIT phase produces a polyline rider→customer (R12.3)',
      () async {
        final ActiveDeliveryMapController controller = _newController();
        controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
        controller.applyOrder(
          _order(
            status: AssignmentStatus.inTransit,
            storeLat: 12.97,
            storeLng: 77.59,
            customerLat: 12.93,
            customerLng: 77.62,
          ),
          null,
        );

        await Future<void>.delayed(Duration.zero);
        expect(controller.phase, LocationPhase.toCustomer);
        expect(controller.routeLines, isNotEmpty);
        final List<GeoPoint> route = controller.routeLines.last;
        expect(route.first.latitude, 12.95);
        expect(route.last.latitude, 12.93);
        expect(route.last.longitude, 77.62);
      },
    );

    test('falls back to StoreInfo coordinates when the order payload has '
        'no store coords (R12.4)', () async {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
      final StoreInfo store = StoreInfo(
        name: 'Hub',
        address: 'Hub address',
        lat: 12.985,
        lng: 77.575,
      );

      controller.applyOrder(
        _order(
          status: AssignmentStatus.accepted,
          customerLat: 12.93,
          customerLng: 77.62,
        ),
        store,
      );

      await Future<void>.delayed(Duration.zero);
      expect(controller.phase, LocationPhase.toStore);
      expect(controller.storePosition, const GeoPoint(12.985, 77.575));
      expect(controller.routeLines.last.last.latitude, 12.985);
      expect(controller.routeLines.last.last.longitude, 77.575);
    });

    test('unconfigured StoreInfo (lat=0, lng=0) does not satisfy the '
        'fallback — phase becomes none and no polyline is drawn', () {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
      final StoreInfo unconfigured = StoreInfo(
        name: 'Hub',
        address: 'Hub address',
        lat: 0,
        lng: 0,
      );

      controller.applyOrder(
        _order(status: AssignmentStatus.accepted),
        unconfigured,
      );

      expect(controller.phase, LocationPhase.none);
      expect(controller.routeLines, isEmpty);
    });

    test('missing customer coords on IN_TRANSIT flips '
        'customerLocationApproximate and does NOT display customer marker '
        '(Bug Fix - Requirements 2.1, 2.3)', () {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));

      controller.applyOrder(
        _order(
          status: AssignmentStatus.inTransit,
          storeLat: 12.97,
          storeLng: 77.59,
        ),
        null,
      );

      expect(controller.customerLocationApproximate, isTrue);
      expect(controller.customerPosition, isNull);
      expect(controller.phase, LocationPhase.none);
      expect(controller.routeLines, isEmpty);
    });
  });

  group('ActiveDeliveryMapController.updateRiderPosition', () {
    test('ignores deltas under 5 m (R25.2)', () {
      final ActiveDeliveryMapController controller = _newController();
      int notifications = 0;
      controller.addListener(() => notifications++);

      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
      expect(notifications, 1);

      // Move ~3 m east at this latitude (1° lng ≈ 108 km, so 0.00003° ≈ 3 m).
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60003));
      expect(notifications, 1, reason: 'sub-5 m delta should be dropped');
      expect(controller.riderPosition, const GeoPoint(12.95, 77.60));

      // Move ~10 m east — should publish.
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60010));
      expect(notifications, 2);
      expect(controller.riderPosition, const GeoPoint(12.95, 77.60010));
    });

    test(
      'updates the rider marker once the move clears the threshold',
      () async {
        final ActiveDeliveryMapController controller = _newController();
        controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
        controller.applyOrder(
          _order(
            status: AssignmentStatus.accepted,
            storeLat: 12.97,
            storeLng: 77.59,
          ),
          null,
        );

        controller.updateRiderPosition(const GeoPoint(12.951, 77.601));

        final MarkerEntry? rider = controller.markers['rider'];
        await Future<void>.delayed(Duration.zero);
        expect(rider, isNotNull);
        expect(rider!.position, const GeoPoint(12.951, 77.601));
        // Polyline first endpoint follows the rider.
        expect(controller.routeLines.last.first.latitude, 12.951);
        expect(controller.routeLines.last.first.longitude, 77.601);
      },
    );
  });

  group('ActiveDeliveryMapController.stops (item 8/9: multi-stop map)', () {
    test('empty when applyOrder is called without a batch', () {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));
      controller.applyOrder(
        _order(
          status: AssignmentStatus.inTransit,
          customerLat: 12.93,
          customerLng: 77.62,
        ),
        null,
      );

      expect(controller.stops, isEmpty);
    });

    test(
      'ranks every in-transit batch order by distance, including the focused one',
      () {
        final ActiveDeliveryMapController controller = _newController();
        controller.updateRiderPosition(const GeoPoint(12.95, 77.60));

        final DeliveryOrder focused = _order(
          orderId: 'near',
          status: AssignmentStatus.inTransit,
          customerLat: 12.951,
          customerLng: 77.601, // very close
        );
        final DeliveryOrder farther = _order(
          orderId: 'far',
          status: AssignmentStatus.inTransit,
          customerLat: 12.20,
          customerLng: 78.20, // far away
        );

        controller.applyOrder(
          focused,
          null,
          batch: <DeliveryOrder>[focused, farther],
        );

        expect(controller.stops, hasLength(2));
        expect(controller.stops[0].order.orderId, 'near');
        expect(controller.stops[0].rank, 1);
        expect(controller.stops[0].isFocused, isTrue);
        expect(controller.stops[1].order.orderId, 'far');
        expect(controller.stops[1].rank, 2);
        expect(controller.stops[1].isFocused, isFalse);
        expect(
          controller.stops[1].distanceMeters,
          greaterThan(controller.stops[0].distanceMeters!),
        );
      },
    );

    test('excludes batch orders that are not in-transit yet', () {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));

      final DeliveryOrder focused = _order(
        orderId: 'in-transit',
        status: AssignmentStatus.inTransit,
        customerLat: 12.951,
        customerLng: 77.601,
      );
      final DeliveryOrder stillAtStore = _order(
        orderId: 'accepted',
        status: AssignmentStatus.accepted,
        customerLat: 12.20,
        customerLng: 78.20,
      );

      controller.applyOrder(
        focused,
        null,
        batch: <DeliveryOrder>[focused, stillAtStore],
      );

      expect(controller.stops, hasLength(1));
      expect(controller.stops.single.order.orderId, 'in-transit');
    });

    test('other-stop markers appear alongside the rider/customer markers', () {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));

      final DeliveryOrder focused = _order(
        orderId: 'near',
        status: AssignmentStatus.inTransit,
        customerLat: 12.951,
        customerLng: 77.601,
      );
      final DeliveryOrder farther = _order(
        orderId: 'far',
        status: AssignmentStatus.inTransit,
        customerLat: 12.20,
        customerLng: 78.20,
      );

      controller.applyOrder(
        focused,
        null,
        batch: <DeliveryOrder>[focused, farther],
      );

      expect(controller.markers.containsKey('rider'), isTrue);
      expect(controller.markers.containsKey('customer'), isTrue);
      expect(controller.markers.containsKey('stop:far'), isTrue);
      // The focused order's own destination is rendered via the
      // 'customer' key, not a duplicate numbered stop marker.
      expect(controller.markers.containsKey('stop:near'), isFalse);
    });

    test('re-ranks stops as the rider moves, without changing focus', () {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(12.95, 77.60));

      final DeliveryOrder focused = _order(
        orderId: 'a',
        status: AssignmentStatus.inTransit,
        customerLat: 12.951,
        customerLng: 77.601,
      );
      final DeliveryOrder other = _order(
        orderId: 'b',
        status: AssignmentStatus.inTransit,
        customerLat: 12.20,
        customerLng: 78.20,
      );

      controller.applyOrder(
        focused,
        null,
        batch: <DeliveryOrder>[focused, other],
      );
      expect(controller.stops[0].order.orderId, 'a');

      // Rider drives far past 'a' towards 'b' — 'b' should now rank closer,
      // but the focused destination (still 'a', from applyOrder) is unchanged.
      controller.updateRiderPosition(const GeoPoint(12.30, 78.10));

      expect(controller.stops[0].order.orderId, 'b');
      expect(
        controller.stops.firstWhere((s) => s.isFocused).order.orderId,
        'a',
      );
    });

    test('ranks a 3-stop batch by real cascading nearest-neighbor, not flat '
        'distance from the rider', () {
      // Same hand-verified geometry as DeliveryOrder.sequenceRoute's test:
      // flat distance-from-rider would rank B before C, but the route
      // must chain through each stop — from A, C is the nearer next hop.
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(1.00, 1.00));

      final DeliveryOrder a = _order(
        orderId: 'a',
        status: AssignmentStatus.inTransit,
        customerLat: 1.01,
        customerLng: 1.00,
      );
      final DeliveryOrder b = _order(
        orderId: 'b',
        status: AssignmentStatus.inTransit,
        customerLat: 1.01,
        customerLng: 1.05,
      );
      final DeliveryOrder c = _order(
        orderId: 'c',
        status: AssignmentStatus.inTransit,
        customerLat: 1.052,
        customerLng: 1.00,
      );

      controller.applyOrder(a, null, batch: <DeliveryOrder>[b, c, a]);

      expect(controller.stops.map((s) => s.order.orderId).toList(), <String>[
        'a',
        'c',
        'b',
      ]);
    });

    test(
      'the map polyline covers the whole planned route, not just the next hop',
      () async {
        final ActiveDeliveryMapController controller = _newController();
        controller.updateRiderPosition(const GeoPoint(1.00, 1.00));

        final DeliveryOrder a = _order(
          orderId: 'a',
          status: AssignmentStatus.inTransit,
          customerLat: 1.01,
          customerLng: 1.00,
        );
        final DeliveryOrder c = _order(
          orderId: 'c',
          status: AssignmentStatus.inTransit,
          customerLat: 1.052,
          customerLng: 1.00,
        );
        final DeliveryOrder b = _order(
          orderId: 'b',
          status: AssignmentStatus.inTransit,
          customerLat: 1.01,
          customerLng: 1.05,
        );

        controller.applyOrder(a, null, batch: <DeliveryOrder>[a, b, c]);

        await Future<void>.delayed(Duration.zero);
        expect(controller.routeLines, [
          [const GeoPoint(1, 1), a.customerPoint],
          [a.customerPoint, c.customerPoint],
          [c.customerPoint, b.customerPoint],
        ]);
      },
    );

    test(
      'distance/ETA reflect only the immediate next leg, not the whole route',
      () async {
        final ActiveDeliveryMapController controller = _newController();
        controller.updateRiderPosition(const GeoPoint(1.00, 1.00));

        final DeliveryOrder a = _order(
          orderId: 'a',
          status: AssignmentStatus.inTransit,
          customerLat: 1.01,
          customerLng: 1.00,
        );
        final DeliveryOrder b = _order(
          orderId: 'b',
          status: AssignmentStatus.inTransit,
          customerLat: 1.01,
          customerLng: 1.05,
        );

        controller.applyOrder(a, null, batch: <DeliveryOrder>[a, b]);

        // Leg 1 (rider -> a) is ~1.1 km; the full trip through b is much
        // longer. The stat must reflect only the next hop.
        await Future<void>.delayed(Duration.zero);
        expect(controller.distanceMeters, isNotNull);
        expect(controller.distanceMeters, lessThan(2000));
        expect(controller.etaMinutes, 9);
      },
    );

    test('phaseBounds encompasses every planned stop, not just the first', () {
      final ActiveDeliveryMapController controller = _newController();
      controller.updateRiderPosition(const GeoPoint(1.00, 1.00));

      final DeliveryOrder a = _order(
        orderId: 'a',
        status: AssignmentStatus.inTransit,
        customerLat: 1.01,
        customerLng: 1.00,
      );
      final DeliveryOrder b = _order(
        orderId: 'b',
        status: AssignmentStatus.inTransit,
        customerLat: 1.01,
        customerLng: 1.05,
      );

      controller.applyOrder(a, null, batch: <DeliveryOrder>[a, b]);

      expect(controller.phaseBounds, isNotNull);
      // b's longitude (1.05) is the farthest east point in the plan — the
      // bounds must stretch out to it, not stop at a's 1.00.
      expect(
        controller.phaseBounds!.northeast.longitude,
        greaterThanOrEqualTo(1.05),
      );
    });
  });
}
