import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/permissions/camera_permission_status.dart';
import '../../../core/providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/app_logger.dart';
import '../../../shared/widgets/app_button.dart';
import '../application/active_delivery_controller.dart';
import '../application/pickup_session_controller.dart';
import '../data/delivery_repository.dart';
import '../domain/assignment_status.dart';
import '../domain/delivery_order.dart';
import '../domain/pickup_batch.dart';
import 'pickup_checklist_sheet.dart';

/// Scans a signed invoice QR and opens the verified order's pickup checklist.
class QrScanScreen extends ConsumerStatefulWidget {
  /// Const constructor.
  const QrScanScreen({super.key});

  @override
  ConsumerState<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends ConsumerState<QrScanScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final MobileScannerController _scanner = MobileScannerController(
    autoStart: false,
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.normal,
  );

  late final AnimationController _scanLineController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat(reverse: true);

  CameraPermissionState? _permission;
  bool _processing = false;
  String? _errorMessage;

  /// Set briefly right after a successful match, before the checklist
  /// sheet opens — gives the rider an unambiguous "you just scanned THIS
  /// order" confirmation at the top of the screen (item 6: avoid
  /// confusion about which order was matched, especially mid-batch).
  String? _matchedOrderNumber;

  // The same visible code can be tried again after the rider taps Scan again.
  String? _blockedCode;
  bool _foreground = true;
  bool _showingChecklist = false;
  bool _syncingCamera = false;

  /// Zoom scale (0.0–1.0) at the start of the current pinch gesture — the
  /// scale delta reported by [GestureDetector.onScaleUpdate] is relative
  /// to gesture start, not absolute, so this anchors it to the scanner's
  /// actual current zoom. Lets a rider pinch in on a small or distant QR
  /// (e.g. one shown on a screen rather than printed) instead of only
  /// being able to physically walk closer.
  double _gestureStartZoom = 0;

  /// Guards [_onBatchEmptied] so a rebuild doesn't schedule a second pop
  /// on top of one already in flight.
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_ensurePermission());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanLineController.dispose();
    unawaited(_scanner.dispose());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && _permission != CameraPermissionState.granted) return;
    unawaited(_syncCamera());
  }

  Future<void> _ensurePermission() async {
    final state = await ref.read(cameraPermissionServiceProvider).ensure();
    if (!mounted) return;
    setState(() => _permission = state);
    if (state == CameraPermissionState.granted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_syncCamera());
      });
    }
  }

  bool get _shouldRunCamera =>
      _permission == CameraPermissionState.granted &&
      _foreground &&
      !_showingChecklist &&
      !_closing;

  Future<void> _syncCamera() async {
    if (_syncingCamera) return;
    _syncingCamera = true;
    try {
      // A lifecycle change can arrive while the native camera is starting.
      while (mounted && _shouldRunCamera != _scanner.value.isRunning) {
        if (_shouldRunCamera) {
          await _scanner.start();
          if (!_scanner.value.isRunning) break;
        } else {
          await _scanner.stop();
        }
      }
    } on MobileScannerException catch (error) {
      if (mounted) {
        AppLogger.warn(LogTopic.delivery, 'Pickup camera failed', error: error);
        setState(() => _errorMessage = 'Could not open the camera. Try again.');
      }
    } finally {
      _syncingCamera = false;
    }
  }

  /// This rectangle is a visual guide. On Android the plugin's native
  /// duplicate check can consume a code before its scan-window filter.
  Rect _scanWindowFor(Size size) {
    final double dimension = math.min(
      320,
      math.min(size.width, size.height) * 0.68,
    );
    return Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2 - 24),
      width: dimension,
      height: dimension,
    );
  }

  static final _invoiceCode = RegExp(
    r'^([1-9][0-9]*)\.([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)$',
  );

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_processing || !_shouldRunCamera) return;

    final codes = <String, RegExpMatch>{};
    var sawQrCode = false;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw == null || raw.isEmpty) continue;
      sawQrCode = true;
      final match = _invoiceCode.firstMatch(raw);
      if (match != null) codes[raw] = match;
    }
    if (codes.length != 1) {
      if (!sawQrCode) return;
      final message = codes.isEmpty
          ? 'Use the pickup QR code printed on the Bakaloo invoice.'
          : 'Point the camera at one invoice QR code at a time.';
      if (_errorMessage != message) setState(() => _errorMessage = message);
      return;
    }

    final code = codes.entries.single;
    if (code.key == _blockedCode) return;
    final version = int.tryParse(code.value[1]!);
    if (version == null) return;

    setState(() {
      _processing = true;
      _errorMessage = null;
    });
    try {
      final repository = ref.read(deliveryRepositoryProvider);
      final active = ref.read(activeDeliveryControllerProvider);
      final verification = await _verify(repository, active, {
        'v': version,
        'token': code.value[2]!,
        'sig': code.value[3]!,
      });
      if (!mounted) return;
      final session = ref.read(pickupSessionControllerProvider);
      session.markVerified(verification.orderId, verification);
      unawaited(HapticFeedback.mediumImpact());

      setState(() {
        _matchedOrderNumber = verification.orderNumber;
        _showingChecklist = true;
      });
      await _syncCamera();
      if (!mounted) return;
      await showPickupChecklistSheet(
        context,
        verification.orderId,
        verification,
      );

      if (!mounted) return;
      _closing = true;
      context.pop();
    } on ApiException catch (error) {
      AppLogger.warn(
        LogTopic.delivery,
        'verify-scan rejected: ${error.backendCode}',
      );
      _showVerificationError(
        code.key,
        error.backendCode == 'ALREADY_VERIFIED'
            ? 'This invoice was already scanned. Open its checklist from Pickup.'
            : error.message,
      );
    } catch (_) {
      _showVerificationError(
        code.key,
        'Could not verify this code. Check your connection and try again.',
      );
    } finally {
      if (mounted && !_closing) {
        setState(() {
          _processing = false;
          _showingChecklist = false;
          _matchedOrderNumber = null;
        });
        unawaited(_syncCamera());
      }
    }
  }

  Future<PickupVerification> _verify(
    DeliveryRepository repository,
    ActiveDeliveryController active,
    Map<String, dynamic> payload,
  ) async {
    try {
      return await repository.verifyScan(payload);
    } on ApiException catch (error) {
      if (error.backendCode != 'ALREADY_VERIFIED') rethrow;
      // The response does not name the order. Recovery is unambiguous for
      // a single pickup. For a batch, the rider picks its verified row.
      final pending = active.batch.where(
        (order) => order.assignmentStatus == AssignmentStatus.accepted,
      );
      if (pending.length != 1) rethrow;
      try {
        return await repository.getPendingChecklist(pending.single.orderId);
      } on ApiException catch (recoveryError) {
        if (recoveryError.backendCode != 'NO_PENDING_CHECKLIST') rethrow;
        throw error;
      }
    }
  }

  void _showVerificationError(String code, String message) {
    if (!mounted) return;
    unawaited(HapticFeedback.heavyImpact());
    setState(() {
      _blockedCode = code;
      _errorMessage = message;
    });
  }

  void _scanAgain() {
    setState(() {
      _blockedCode = null;
      _errorMessage = null;
    });
    unawaited(_syncCamera());
  }

  @override
  Widget build(BuildContext context) {
    final PickupSessionController session = ref.watch(
      pickupSessionControllerProvider,
    );
    final ActiveDeliveryController active = ref.watch(
      activeDeliveryControllerProvider,
    );
    final int total = active.batch.length;
    // Shown before any scan happens (item 6): the QR itself carries no
    // order id, so this is the only place the rider sees which order(s)
    // they're collecting for ahead of time, not just after a match.
    final String pendingOrderNumbers = active.batch
        .where(
          (DeliveryOrder o) =>
              session.statusFor(o.orderId) != PickupScanStatus.pickedUp,
        )
        .map((DeliveryOrder o) => '#${o.orderNumber}')
        .join(', ');

    // The batch this scanner is working through can empty out from
    // underneath it — an admin cancelling or force-delivering the order
    // being scanned removes it from ActiveDeliveryController live, but
    // nothing else about this full-screen camera UI would otherwise
    // notice: the camera keeps running and the header just goes stale
    // (`session.totalCount` still reflects the original count), leaving
    // the rider stuck on a scanner for an order that's already gone.
    // Close it automatically instead of waiting for the rider to
    // manually back out.
    if (total == 0 && !_closing && !_processing) {
      _closing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('This order is no longer available')),
        );
        context.pop();
      });
    }

    return PopScope(
      canPop: !_processing,
      child: Scaffold(
        backgroundColor: AppColors.black,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final Size viewport = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              final Rect scanWindow = _scanWindowFor(viewport);

              return Stack(
                children: <Widget>[
                  if (_permission == CameraPermissionState.granted)
                    GestureDetector(
                      onScaleStart: (_) =>
                          _gestureStartZoom = _scanner.value.zoomScale,
                      onScaleUpdate: (ScaleUpdateDetails details) {
                        final double next =
                            (_gestureStartZoom + (details.scale - 1) * 0.6)
                                .clamp(0.0, 1.0);
                        unawaited(_scanner.setZoomScale(next));
                      },
                      child: MobileScanner(
                        controller: _scanner,
                        onDetect: _onDetect,
                        tapToFocus: true,
                        errorBuilder: (context, _) => Center(
                          child: TextButton(
                            onPressed: _scanAgain,
                            style: TextButton.styleFrom(foregroundColor: AppColors.white),
                            child: const Text('Retry camera'),
                          ),
                        ),
                        overlayBuilder:
                            (BuildContext context, BoxConstraints _) {
                              return AnimatedBuilder(
                                animation: _scanLineController,
                                builder: (BuildContext context, Widget? child) {
                                  return IgnorePointer(
                                    child: CustomPaint(
                                      size: viewport,
                                      painter: _ScannerOverlayPainter(
                                        scanWindow: scanWindow,
                                        scanLineProgress:
                                            _scanLineController.value,
                                        matched: _matchedOrderNumber != null,
                                      ),
                                    ),
                                  );
                                },
                              );
                            },
                      ),
                    )
                  else
                    const ColoredBox(color: AppColors.black),
                  if (_permission == CameraPermissionState.granted &&
                      _matchedOrderNumber == null &&
                      _errorMessage == null)
                    _ScanInstruction(top: scanWindow.bottom + 20),
                  _TopBar(
                    collected: session.pickedUpCount,
                    total: total == 0 ? session.totalCount : total,
                    onClose: _processing ? null : () => context.pop(),
                  ),
                  if (pendingOrderNumbers.isNotEmpty &&
                      _matchedOrderNumber == null)
                    _PendingOrdersLabel(orderNumbers: pendingOrderNumbers),
                  if (_matchedOrderNumber != null)
                    _MatchedBanner(orderNumber: _matchedOrderNumber!),
                  if (_permission != null &&
                      _permission != CameraPermissionState.granted)
                    _PermissionBlocker(
                      state: _permission!,
                      onOpenSettings: () => ref
                          .read(cameraPermissionServiceProvider)
                          .openAppSettings(),
                      onRetry: _ensurePermission,
                    ),
                  if (_errorMessage != null)
                    _ErrorBanner(message: _errorMessage!, onRetry: _scanAgain),
                  if (_processing && !_showingChecklist)
                    const Center(
                      child: CircularProgressIndicator(color: AppColors.white),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Dimmed scrim with a clear cutout over the scan window, white corner
/// brackets, and a soft animated sweep line — the standard "viewfinder"
/// pattern used by UPI/payment-app scanners (Google Pay, PhonePe, etc.),
/// so riders get an immediately familiar, professional scanning UI rather
/// than a bare full-screen camera feed. Turns green briefly on a match.
class _ScannerOverlayPainter extends CustomPainter {
  const _ScannerOverlayPainter({
    required this.scanWindow,
    required this.scanLineProgress,
    required this.matched,
  });

  final Rect scanWindow;
  final double scanLineProgress;
  final bool matched;

  static const double _cornerRadius = 16;
  static const double _bracketLength = 30;
  static const double _bracketStroke = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final RRect cutout = RRect.fromRectAndRadius(scanWindow, const Radius.circular(_cornerRadius));

    final Path scrimPath = Path.combine(
      PathOperation.difference,
      Path()..addRect(Rect.fromLTWH(0, 0, size.width, size.height)),
      Path()..addRRect(cutout),
    );
    canvas.drawPath(scrimPath, Paint()..color = const Color(0xB3000000));

    final Color accent = matched ? AppColors.success : AppColors.white;

    canvas.drawRRect(
      cutout,
      Paint()
        ..color = accent.withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    final Paint bracketPaint = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = _bracketStroke
      ..strokeCap = StrokeCap.round;

    void drawCorner(Offset corner, Offset horizontal, Offset vertical) {
      canvas.drawLine(corner, corner + horizontal * _bracketLength, bracketPaint);
      canvas.drawLine(corner, corner + vertical * _bracketLength, bracketPaint);
    }

    drawCorner(scanWindow.topLeft, const Offset(1, 0), const Offset(0, 1));
    drawCorner(scanWindow.topRight, const Offset(-1, 0), const Offset(0, 1));
    drawCorner(scanWindow.bottomLeft, const Offset(1, 0), const Offset(0, -1));
    drawCorner(scanWindow.bottomRight, const Offset(-1, 0), const Offset(0, -1));

    if (!matched) {
      final double lineY = scanWindow.top + scanWindow.height * scanLineProgress;
      final Rect lineRect = Rect.fromLTWH(scanWindow.left + 10, lineY - 1, scanWindow.width - 20, 2);
      final Paint linePaint = Paint()
        ..shader = LinearGradient(
          colors: <Color>[
            Colors.white.withValues(alpha: 0),
            Colors.white.withValues(alpha: 0.85),
            Colors.white.withValues(alpha: 0),
          ],
        ).createShader(lineRect);
      canvas.drawRect(lineRect, linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ScannerOverlayPainter oldDelegate) =>
      oldDelegate.scanWindow != scanWindow ||
      oldDelegate.scanLineProgress != scanLineProgress ||
      oldDelegate.matched != matched;
}

class _ScanInstruction extends StatelessWidget {
  const _ScanInstruction({required this.top});

  final double top;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: top,
      left: 24,
      right: 24,
      child: Text(
        'Align the QR code within the frame',
        textAlign: TextAlign.center,
        style: AppTypography.body.copyWith(color: AppColors.white.withValues(alpha: 0.85)),
      ),
    );
  }
}

/// Shown at the top before any scan happens — which order(s) this scan
/// session is collecting for, so the rider has that context up front
/// rather than only finding out after a QR is matched.
class _PendingOrdersLabel extends StatelessWidget {
  const _PendingOrdersLabel({required this.orderNumbers});

  final String orderNumbers;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 64,
      left: 16,
      right: 16,
      child: Text(
        'Scanning for $orderNumbers',
        textAlign: TextAlign.center,
        style: AppTypography.label.copyWith(color: AppColors.white.withValues(alpha: 0.75)),
      ),
    );
  }
}

class _MatchedBanner extends StatelessWidget {
  const _MatchedBanner({required this.orderNumber});

  final String orderNumber;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 64,
      left: 16,
      right: 16,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.success,
          borderRadius: BorderRadius.circular(12),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: AppColors.success.withValues(alpha: 0.4),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const Icon(Icons.check_circle, color: AppColors.white, size: 20),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'Order #$orderNumber matched',
                  textAlign: TextAlign.center,
                  style: AppTypography.label.copyWith(color: AppColors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.collected, required this.total, required this.onClose});

  final int collected;
  final int total;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 8,
      left: 8,
      right: 8,
      child: Row(
        children: <Widget>[
          DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.black.withValues(alpha: 0.5),
              shape: BoxShape.circle,
            ),
            child: IconButton(
              icon: const Icon(Icons.close, color: AppColors.white),
              onPressed: onClose,
            ),
          ),
          const Spacer(),
          if (total > 0)
            DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Text(
                  '$collected of $total collected',
                  style: AppTypography.label.copyWith(color: AppColors.white),
                ),
              ),
            ),
          const Spacer(),
          const SizedBox(width: 48),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 16,
      right: 16,
      bottom: 32,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.danger,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: <Widget>[
              const Icon(Icons.error_outline, color: AppColors.white, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: AppTypography.body.copyWith(color: AppColors.white),
                ),
              ),
              TextButton(
                onPressed: onRetry,
                style: TextButton.styleFrom(foregroundColor: AppColors.white),
                child: const Text('Scan again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PermissionBlocker extends StatelessWidget {
  const _PermissionBlocker({
    required this.state,
    required this.onOpenSettings,
    required this.onRetry,
  });

  final CameraPermissionState state;
  final VoidCallback onOpenSettings;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final bool permanentlyDenied = state == CameraPermissionState.deniedForever ||
        state == CameraPermissionState.restricted;

    return ColoredBox(
      color: AppColors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.camera_alt_outlined, size: 48, color: AppColors.white),
              const SizedBox(height: 16),
              Text(
                'Camera access needed',
                textAlign: TextAlign.center,
                style: AppTypography.heading.copyWith(color: AppColors.white),
              ),
              const SizedBox(height: 8),
              Text(
                permanentlyDenied
                    ? 'Enable camera access in Settings to scan pickup QR codes.'
                    : 'We need your camera to scan invoice QR codes at pickup.',
                textAlign: TextAlign.center,
                style: AppTypography.body.copyWith(color: AppColors.white.withValues(alpha: 0.8)),
              ),
              const SizedBox(height: 20),
              AppButton(
                label: permanentlyDenied ? 'Open Settings' : 'Allow Camera',
                onPressed: permanentlyDenied ? onOpenSettings : () => onRetry(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
