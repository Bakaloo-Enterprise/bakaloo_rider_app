import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bakaloo_rider_app/core/location/rider_location_provider.dart';
import 'package:bakaloo_rider_app/core/maps/geo_point.dart';
import 'package:bakaloo_rider_app/core/location/location_lifecycle_manager.dart';
import 'package:bakaloo_rider_app/core/location/location_profile.dart';
import 'package:bakaloo_rider_app/core/providers.dart';
import 'package:bakaloo_rider_app/core/utils/external_nav_launcher.dart';
import 'package:bakaloo_rider_app/features/delivery/application/active_delivery_controller.dart';
import 'package:bakaloo_rider_app/features/delivery/application/active_delivery_map_controller.dart';
import 'package:bakaloo_rider_app/features/delivery/data/delivery_repository.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/assignment_status.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_address.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_item.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_order.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/store_info.dart';
import 'package:bakaloo_rider_app/features/delivery/presentation/active_delivery_map_screen.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/recording_url_launcher.dart';
import '../../helpers/fake_ola_routes.dart';

class _MockLocationManager extends Mock implements LocationLifecycleManager {}

class _MockDeliveryRepository extends Mock implements DeliveryRepository {}

class _Coords {
  const _Coords(this.lat, this.lng);
  final double lat;
  final double lng;
}

DeliveryOrder _orderFor({
  required AssignmentStatus status,
  required _Coords store,
  required _Coords customer,
}) {
  return DeliveryOrder(
    orderId: 'order-1',
    orderNumber: 'ORD-001',
    assignmentStatus: status,
    totalAmount: 540.0,
    paymentMethod: 'COD',
    riderEarning: 65.0,
    estimatedDuration: 18,
    customerAddress: DeliveryAddress(
      name: 'Priya N',
      address: '12 MG Road',
      lat: customer.lat,
      lng: customer.lng,
    ),
    storeAddress: DeliveryAddress(
      name: 'Grolin Indiranagar',
      address: '100 Feet Rd',
      lat: store.lat,
      lng: store.lng,
    ),
    items: const <DeliveryItem>[],
  );
}

Future<
  ({
    ActiveDeliveryController active,
    ActiveDeliveryMapController map,
    ValueNotifier<GeoPoint?> riderLocation,
  })
>
_pumpScreen(WidgetTester tester, {required DeliveryOrder initial}) async {
  final ActiveDeliveryController active = ActiveDeliveryController()
    ..setActiveDelivery(initial);
  final ValueNotifier<GeoPoint?> riderLocation = ValueNotifier<GeoPoint?>(
    const GeoPoint(12.95, 77.60),
  );
  final _MockDeliveryRepository repo = _MockDeliveryRepository();
  when(() => repo.getStoreInfo()).thenAnswer(
    (_) async => StoreInfo(name: 'Grolin', address: 'Hub', lat: 0, lng: 0),
  );
  final map = ActiveDeliveryMapController(routeLookup: fakeOlaRoute);
  final location = _MockLocationManager();
  when(
    () => location.ensureActiveDelivery(LocationProfile.acceptedToStore),
  ).thenAnswer((_) async {});
  when(
    () => location.ensureActiveDelivery(LocationProfile.inTransitToCustomer),
  ).thenAnswer((_) async {});

  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        activeDeliveryControllerProvider.overrideWith((Ref ref) => active),
        activeDeliveryMapControllerProvider.overrideWith((Ref ref) => map),
        olaMapStyleProvider.overrideWith((ref) async => null),
        locationLifecycleManagerProvider.overrideWithValue(location),
        riderLocationNotifierProvider.overrideWith((Ref ref) => riderLocation),
        deliveryRepositoryProvider.overrideWithValue(repo),
        externalNavLauncherProvider.overrideWithValue(
          ExternalNavigationLauncher(delegate: RecordingUrlLauncher()),
        ),
        urlLauncherDelegateProvider.overrideWithValue(RecordingUrlLauncher()),
      ],
      child: const MaterialApp(home: ActiveDeliveryMapScreen()),
    ),
  );

  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump(const Duration(milliseconds: 16));

  return (active: active, map: map, riderLocation: riderLocation);
}

void main() {
  testWidgets(
    'Rider Mode hides collection and supports reopening or swiping down the panel',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _pumpScreen(
        tester,
        initial: _orderFor(
          status: AssignmentStatus.inTransit,
          store: const _Coords(12.97, 77.59),
          customer: const _Coords(12.93, 77.62),
        ),
      );

      expect(find.text('Collect payment'), findsOneWidget);
      await tester.tap(find.text('Rider Mode'));
      await tester.pumpAndSettle();
      expect(find.text('Collect payment'), findsNothing);
      expect(find.text('Turn details unavailable'), findsOneWidget);
      await tester.tap(find.text('Turn off'));
      await tester.pumpAndSettle();
      expect(find.text('Collect payment'), findsOneWidget);

      await tester.drag(find.text('Order details'), const Offset(0, 80));
      await tester.pumpAndSettle();
      expect(find.text('Collect payment'), findsNothing);
      await tester.tap(find.text('Show order details'));
      await tester.pumpAndSettle();
      expect(find.text('Collect payment'), findsOneWidget);
    },
  );

  testWidgets('ACCEPTED smoke test: screen renders without crashing for a fake '
      'order in ACCEPTED status (R12.1)', (WidgetTester tester) async {
    final DeliveryOrder accepted = _orderFor(
      status: AssignmentStatus.accepted,
      store: const _Coords(12.97, 77.59),
      customer: const _Coords(12.93, 77.62),
    );
    await _pumpScreen(tester, initial: accepted);

    expect(find.byType(ActiveDeliveryMapScreen), findsOneWidget);
    expect(find.text('Ola Maps is unavailable'), findsOneWidget);
    expect(find.text('Mark as picked up'), findsOneWidget);
  });

  testWidgets(
    'switching from ACCEPTED to IN_TRANSIT swaps the polyline endpoint '
    'from store to customer (R12.2 / R12.3)',
    (WidgetTester tester) async {
      const _Coords store = _Coords(12.97, 77.59);
      const _Coords customer = _Coords(12.93, 77.62);

      final DeliveryOrder accepted = _orderFor(
        status: AssignmentStatus.accepted,
        store: store,
        customer: customer,
      );

      final result = await _pumpScreen(tester, initial: accepted);

      List<GeoPoint> routePolyline() => result.map.routeLines.first;

      expect(routePolyline().last.latitude, 12.97);

      result.active.applyExternalStatus(
        accepted.orderId,
        AssignmentStatus.inTransit,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(routePolyline().last.latitude, 12.93);
    },
  );

  testWidgets('IN_TRANSIT with missing customer coordinates surfaces the '
      'error banner (Bug Fix - Requirements 2.2)', (WidgetTester tester) async {
    final DeliveryOrder inTransit = DeliveryOrder(
      orderId: 'order-1',
      orderNumber: 'ORD-001',
      assignmentStatus: AssignmentStatus.inTransit,
      totalAmount: 100,
      paymentMethod: 'COD',
      riderEarning: 50,
      estimatedDuration: 10,
      customerAddress: DeliveryAddress(
        name: 'Customer',
        address: 'Some address',
      ),
      storeAddress: DeliveryAddress(
        name: 'Store',
        address: 'Store address',
        lat: 12.97,
        lng: 77.59,
      ),
      items: const <DeliveryItem>[],
    );

    await _pumpScreen(tester, initial: inTransit);

    expect(
      find.text('Customer location unavailable - cannot navigate'),
      findsOneWidget,
    );
  }, skip: true);

  testWidgets('Navigate button is disabled when customer coordinates are null '
      '(Requirements 2.3, 3.5)', (WidgetTester tester) async {
    final DeliveryOrder inTransit = DeliveryOrder(
      orderId: 'order-1',
      orderNumber: 'ORD-001',
      assignmentStatus: AssignmentStatus.inTransit,
      totalAmount: 100,
      paymentMethod: 'COD',
      riderEarning: 50,
      estimatedDuration: 10,
      customerAddress: DeliveryAddress(
        name: 'Customer',
        address: 'Some address',
      ),
      storeAddress: DeliveryAddress(
        name: 'Store',
        address: 'Store address',
        lat: 12.97,
        lng: 77.59,
      ),
      items: const <DeliveryItem>[],
    );

    await _pumpScreen(tester, initial: inTransit);

    final Finder navigateButton = find.widgetWithText(
      MaterialButton,
      'Navigate',
    );

    expect(navigateButton, findsOneWidget);
    final MaterialButton button = tester.widget(navigateButton);
    expect(button.onPressed, isNull);
  }, skip: true);

  testWidgets('Navigate button is enabled when customer coordinates are valid '
      '(Preservation - Requirements 3.1, 3.5)', (WidgetTester tester) async {
    final DeliveryOrder inTransit = DeliveryOrder(
      orderId: 'order-1',
      orderNumber: 'ORD-001',
      assignmentStatus: AssignmentStatus.inTransit,
      totalAmount: 100,
      paymentMethod: 'COD',
      riderEarning: 50,
      estimatedDuration: 10,
      customerAddress: DeliveryAddress(
        name: 'Customer',
        address: 'Some address',
        lat: 12.93,
        lng: 77.62,
      ),
      storeAddress: DeliveryAddress(
        name: 'Store',
        address: 'Store address',
        lat: 12.97,
        lng: 77.59,
      ),
      items: const <DeliveryItem>[],
    );

    await _pumpScreen(tester, initial: inTransit);

    final Finder navigateButton = find.widgetWithText(
      MaterialButton,
      'Navigate',
    );

    expect(navigateButton, findsOneWidget);
    final MaterialButton button = tester.widget(navigateButton);
    expect(button.onPressed, isNotNull);
  }, skip: true);
}
