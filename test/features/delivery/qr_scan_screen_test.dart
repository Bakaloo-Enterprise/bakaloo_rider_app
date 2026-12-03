import 'dart:async';

import 'package:bakaloo_rider_app/app/router.dart';
import 'package:bakaloo_rider_app/core/network/api_exception.dart';
import 'package:bakaloo_rider_app/core/permissions/camera_permission_service.dart';
import 'package:bakaloo_rider_app/core/permissions/camera_permission_status.dart';
import 'package:bakaloo_rider_app/core/providers.dart';
import 'package:bakaloo_rider_app/features/delivery/application/active_delivery_controller.dart';
import 'package:bakaloo_rider_app/features/delivery/data/delivery_repository.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/assignment_status.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_address.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/delivery_order.dart';
import 'package:bakaloo_rider_app/features/delivery/domain/pickup_batch.dart';
import 'package:bakaloo_rider_app/features/delivery/presentation/pickup_batch_screen.dart';
import 'package:bakaloo_rider_app/features/delivery/presentation/qr_scan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:mocktail/mocktail.dart';

class _Repository extends Mock implements DeliveryRepository {}

class _CameraPermission extends Mock implements CameraPermissionService {}

class _Scanner extends MobileScannerPlatform {
  final captures = StreamController<BarcodeCapture?>.broadcast(sync: true);
  StartOptions? options;
  int windowUpdates = 0;

  @override
  Stream<BarcodeCapture?> get barcodesStream => captures.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<void> updateScanWindow(Rect? window) async => windowUpdates++;

  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async {
    options = startOptions;
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.off,
      size: Size(480, 640),
    );
  }

  void detect(String value, [String? second]) {
    captures.add(
      BarcodeCapture(
        barcodes: [
          Barcode(rawValue: value, format: BarcodeFormat.qrCode),
          if (second != null)
            Barcode(rawValue: second, format: BarcodeFormat.qrCode),
        ],
      ),
    );
  }
}

const _raw = '1.ABCdef123_-.Ab_123';
const _payload = {'v': 1, 'token': 'ABCdef123_-', 'sig': 'Ab_123'};
const _checklist = PickupVerification(
  orderId: 'order-1',
  orderNumber: 'BKL-CHECK-001',
  customerName: 'Test customer',
  customerPhone: '',
  addressLine: 'Pickup test address',
  lat: null,
  lng: null,
  deliveryNotes: null,
  deliveryInstructions: null,
  items: [],
);

DeliveryOrder _order(AssignmentStatus status) => DeliveryOrder(
  orderId: _checklist.orderId,
  orderNumber: _checklist.orderNumber,
  assignmentStatus: status,
  totalAmount: 100,
  paymentMethod: 'COD',
  riderEarning: 10,
  estimatedDuration: 20,
  customerAddress: DeliveryAddress(name: 'Customer', address: 'Test'),
  storeAddress: DeliveryAddress(name: 'Store', address: 'Test'),
  items: const [],
);

Future<void> _openScanner(
  WidgetTester tester,
  _Repository repo,
  _Scanner scanner,
) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final original = MobileScannerPlatform.instance;
  MobileScannerPlatform.instance = scanner;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    MobileScannerPlatform.instance = original;
    await scanner.captures.close();
  });

  final camera = _CameraPermission();
  when(camera.ensure).thenAnswer((_) async => CameraPermissionState.granted);
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const PickupBatchScreen()),
      GoRoute(path: AppRoutes.qrScan, builder: (_, _) => const QrScanScreen()),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        cameraPermissionServiceProvider.overrideWithValue(camera),
        deliveryRepositoryProvider.overrideWithValue(repo),
        activeDeliveryControllerProvider.overrideWith(
          (_) => ActiveDeliveryController(repository: repo),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.textContaining('batch FINAL'), findsNothing);
  expect(find.text('0 of 1 collected'), findsOneWidget);
  await tester.tap(find.text('Scan Order'));
  await _frame(tester);
  expect(scanner.options?.formats, [BarcodeFormat.qrCode]);
  expect(scanner.options?.detectionSpeed, DetectionSpeed.normal);
  expect(scanner.windowUpdates, 0);
}

Future<void> _frame(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

_Repository _repo() {
  final repo = _Repository();
  when(
    () => repo.getOrders(),
  ).thenAnswer((_) async => [_order(AssignmentStatus.accepted)]);
  when(() => repo.getPendingChecklist(_checklist.orderId)).thenThrow(
    const ApiUnknownException(
      'No checklist',
      backendCode: 'NO_PENDING_CHECKLIST',
    ),
  );
  return repo;
}

void main() {
  testWidgets(
    'invoice QR opens its checklist and confirmation collects the order',
    (tester) async {
      final repo = _repo();
      final scanner = _Scanner();
      var collected = false;
      when(() => repo.getOrders()).thenAnswer(
        (_) async => [
          _order(
            collected ? AssignmentStatus.inTransit : AssignmentStatus.accepted,
          ),
        ],
      );
      when(() => repo.verifyScan(_payload)).thenAnswer((_) async => _checklist);
      when(() => repo.markPickedUp(_checklist.orderId)).thenAnswer((_) async {
        collected = true;
      });
      await _openScanner(tester, repo, scanner);

      scanner.detect(_raw, '1.otherToken.otherSig');
      await _frame(tester);
      expect(
        find.text('Point the camera at one invoice QR code at a time.'),
        findsOneWidget,
      );
      verifyNever(() => repo.verifyScan(any()));

      scanner.detect('  $_raw\n');
      await _frame(tester);
      expect(find.text('Confirm Pickup'), findsOneWidget);
      await tester.tap(find.text('Confirm Pickup'));
      await _frame(tester);
      await tester.pumpAndSettle();
      expect(find.text('1 of 1 collected'), findsOneWidget);
      verify(() => repo.verifyScan(_payload)).called(1);
      verify(() => repo.markPickedUp(_checklist.orderId)).called(1);
    },
  );

  testWidgets('the same invoice can be retried after a connection failure', (
    tester,
  ) async {
    final repo = _repo();
    final scanner = _Scanner();
    var calls = 0;
    when(() => repo.verifyScan(_payload)).thenAnswer((_) async {
      if (++calls == 1) throw const ApiNetworkException('Connection lost');
      return _checklist;
    });
    await _openScanner(tester, repo, scanner);

    scanner.detect(_raw);
    await _frame(tester);
    expect(find.text('Connection lost'), findsOneWidget);
    scanner.detect(_raw);
    await _frame(tester);
    expect(calls, 1);

    await tester.tap(find.text('Scan again'));
    scanner.detect(_raw);
    await _frame(tester);
    expect(find.text('Confirm Pickup'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('an already verified sole pickup opens the pending checklist', (
    tester,
  ) async {
    final repo = _repo();
    final scanner = _Scanner();
    await _openScanner(tester, repo, scanner);
    when(() => repo.verifyScan(_payload)).thenThrow(
      const ApiUnknownException(
        'Already verified',
        backendCode: 'ALREADY_VERIFIED',
      ),
    );
    when(
      () => repo.getPendingChecklist(_checklist.orderId),
    ).thenAnswer((_) async => _checklist);

    scanner.detect(_raw);
    await _frame(tester);
    expect(find.text('Confirm Pickup'), findsOneWidget);
  });
}
