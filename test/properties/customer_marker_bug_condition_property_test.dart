// Bug Condition Exploration Test — Customer Marker Displayed at Rider
// Position When Coordinates Missing
//
// **Property 1: Bug Condition** - Customer Marker Displayed at Rider
// Position When Coordinates Missing
//
// For any order where customer coordinates are null
// (`customerAddress.lat` is null OR `customerAddress.lng` is null), the
// UNFIXED `applyOrder` method incorrectly displays a customer marker at
// the rider's position instead of not displaying it at all.
//
// **Expected Behavior (after fix)**:
// - No customer marker displayed when coordinates are missing
// - `customerPosition` should be null
// - No customer marker in the markers set
// - `customerLocationApproximate` should be TRUE
//
// **Validates: Requirements 1.1, 2.1**

import 'package:glados/glados.dart';

import '../helpers/fake_ola_routes.dart';

import 'package:bakaloo_rider_app/core/maps/geo_point.dart';
import 'package:bakaloo_rider_app/features/delivery/application/active_delivery_map_controller.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/assignment_status.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_address.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_item.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_order.dart';

DeliveryOrder _orderWithNullCustomerCoords({
  required AssignmentStatus status,
  double? storeLat,
  double? storeLng,
}) {
  return DeliveryOrder(
    orderId: 'order-bug-test',
    orderNumber: 'ORD-BUG-001',
    assignmentStatus: status,
    totalAmount: 100,
    paymentMethod: 'COD',
    riderEarning: 50,
    estimatedDuration: 12,
    customerAddress: DeliveryAddress(
      name: 'Customer',
      address: 'Drop addr',
      lat: null,
      lng: null,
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
  group('Property 1: Bug Condition - Customer Marker at Rider Position', () {
    Glados<AssignmentStatus>(
      any.choose<AssignmentStatus>(AssignmentStatus.values),
    ).test('Bug Condition: Customer marker should NOT be displayed when '
        'customer coordinates are missing', (AssignmentStatus status) {
      final ActiveDeliveryMapController controller = _newController();

      const GeoPoint riderPos = GeoPoint(12.9716, 77.5946);
      controller.updateRiderPosition(riderPos);

      final DeliveryOrder order = _orderWithNullCustomerCoords(
        status: status,
        storeLat: 12.97,
        storeLng: 77.59,
      );

      controller.applyOrder(order, null);

      expect(
        controller.customerPosition,
        isNull,
        reason:
            'customerPosition should be null when customer coordinates '
            'are missing',
      );

      expect(
        controller.markers.containsKey('customer'),
        isFalse,
        reason:
            'markers should NOT contain a customer entry when '
            'customer coordinates are missing',
      );

      expect(
        controller.customerLocationApproximate,
        isTrue,
        reason:
            'customerLocationApproximate should be true when customer '
            'coordinates are missing',
      );

      if (status == AssignmentStatus.inTransit) {
        expect(
          controller.routeLines,
          isEmpty,
          reason:
              'polylines should be empty when customer coordinates are '
              'missing in IN_TRANSIT phase',
        );
        expect(
          controller.phase,
          LocationPhase.none,
          reason:
              'phase should be none when customer coordinates are '
              'missing in IN_TRANSIT phase',
        );
      }
    });

    Glados<int>(any.int).test(
      'Bug Condition: Customer marker should NOT follow rider movement '
      'when customer coordinates are missing',
      (int _) {
        final ActiveDeliveryMapController controller = _newController();

        const GeoPoint initialRiderPos = GeoPoint(12.9716, 77.5946);
        controller.updateRiderPosition(initialRiderPos);

        final DeliveryOrder order = _orderWithNullCustomerCoords(
          status: AssignmentStatus.inTransit,
          storeLat: 12.97,
          storeLng: 77.59,
        );

        controller.applyOrder(order, null);
        expect(controller.customerPosition, isNull);

        const GeoPoint newRiderPos = GeoPoint(12.9800, 77.6000);
        controller.updateRiderPosition(newRiderPos);

        expect(
          controller.customerPosition,
          isNull,
          reason:
              'customerPosition should remain null after rider movement '
              'when customer coordinates are missing',
        );

        expect(
          controller.markers.containsKey('customer'),
          isFalse,
          reason:
              'markers should still NOT contain a customer entry '
              'after rider movement',
        );
      },
    );

    Glados<int>(any.int).test(
      'Bug Condition: Concrete example from design - IN_TRANSIT with null '
      'customer coordinates',
      (int _) {
        final ActiveDeliveryMapController controller = _newController();

        const GeoPoint riderPos = GeoPoint(12.9716, 77.5946);
        controller.updateRiderPosition(riderPos);

        final DeliveryOrder order = _orderWithNullCustomerCoords(
          status: AssignmentStatus.inTransit,
          storeLat: 12.97,
          storeLng: 77.59,
        );

        controller.applyOrder(order, null);

        expect(controller.customerPosition, isNull);
        expect(controller.markers.containsKey('customer'), isFalse);
        expect(controller.customerLocationApproximate, isTrue);
        expect(controller.routeLines, isEmpty);
        expect(controller.phase, LocationPhase.none);
      },
    );
  });
}
