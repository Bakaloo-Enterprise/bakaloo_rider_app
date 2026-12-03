import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import '../../../core/maps/geo.dart';
import '../../../core/maps/geo_bounds.dart';
import '../../../core/maps/geo_point.dart';
import '../../../core/maps/ola_maps_service.dart';
import '../../../core/maps/route_path.dart';
import '../../../core/location/rider_location_provider.dart';
import '../domain/assignment_status.dart';
import '../domain/delivery_address.dart';
import '../domain/delivery_order.dart';
import '../domain/store_info.dart';

/// Active route phase rendered by [ActiveDeliveryMapController].
enum LocationPhase { toStore, toCustomer, none }

/// A keyed marker entry used for idempotent rebuilds.
@immutable
class MarkerEntry {
  const MarkerEntry({
    required this.id,
    required this.position,
    this.rank,
    this.bearing,
  });

  final String id;
  final GeoPoint position;
  final int? rank;
  final double? bearing;

  @override
  bool operator ==(Object other) =>
      other is MarkerEntry &&
      other.id == id &&
      other.position == position &&
      other.rank == rank &&
      other.bearing == bearing;

  @override
  int get hashCode => Object.hash(id, position, rank, bearing);
}

/// One entry in [ActiveDeliveryMapController.stops] — every in-transit
/// batch order the rider still has to deliver, ranked by live distance
/// (item 8/9: "map inside both order show, calculate which closest and
/// which longest"). The currently-focused order (the one the polyline
/// and step panel target) is included too, always at whatever rank its
/// real distance earns it.
@immutable
class DeliveryStopInfo {
  const DeliveryStopInfo({
    required this.order,
    required this.position,
    required this.rank,
    required this.isFocused,
    this.distanceMeters,
  });

  final DeliveryOrder order;
  final GeoPoint position;

  /// 1-based position in the distance-sorted list (1 = closest).
  final int rank;

  final bool isFocused;

  /// `null` when the rider's live GPS position isn't known yet.
  final double? distanceMeters;
}

typedef RiderTurn = ({
  OlaRouteStep step,
  double distanceMeters,
  GeoPoint position,
});
typedef _PositionedManeuver = ({OlaRouteStep step, double offset});

typedef RouteLookup = Future<OlaRoute?> Function(GeoPoint from, GeoPoint to);

/// Tracks the active delivery pins, route and Ola driving estimates.
class ActiveDeliveryMapController extends ChangeNotifier {
  ActiveDeliveryMapController({required RouteLookup routeLookup})
    : _routeLookup = routeLookup;

  final RouteLookup _routeLookup;

  GeoPoint? get riderPosition => _riderPosition;
  GeoPoint? _riderPosition;

  Map<String, MarkerEntry> get markers => _markers;
  Map<String, MarkerEntry> _markers = const <String, MarkerEntry>{};
  List<List<GeoPoint>> get routeLines {
    final match = _match;
    if (!_riderMode || match == null) return _routeLines;
    final remaining = _path!.remainingFrom(match.offsetMeters);
    return remaining.length > 1 ? [remaining] : const [];
  }

  List<List<GeoPoint>> _routeLines = const [];
  bool get routeUnavailable => _routeUnavailable;
  bool _routeUnavailable = false;

  bool get riderMode => _riderMode;
  bool _riderMode = false;
  RoutePath? _path;
  RouteMatch? _match;
  RouteMatch? _previousMatch;
  List<_PositionedManeuver> _maneuvers = const [];
  RiderGpsFix? _fix;
  Timer? _fixExpiry;
  bool _gpsExpired = false;
  int _offRouteFixes = 0;
  bool _fetching = false;
  DateTime? _requestedAt;

  bool get hasReliableGps =>
      _riderPosition != null &&
      !_gpsExpired &&
      (_fix?.accuracyMeters ?? 18) <= 45;
  bool get isOnRoute => _match != null;
  bool get hasManeuvers => _maneuvers.isNotEmpty;
  bool get routing => _fetching;
  double? get routeBearing => _match?.bearing;
  GeoPoint? get cameraTarget {
    final match = _match;
    return match == null
        ? (hasReliableGps ? _riderPosition : null)
        : _path!.pointAt(match.offsetMeters + 38);
  }

  RiderTurn? get nextTurn {
    final match = _match;
    final path = _path;
    final route = _routes.firstOrNull;
    if (match == null || path == null || route == null || path.length <= 0)
      return null;
    for (final maneuver in _maneuvers) {
      if (maneuver.offset + 6 < match.offsetMeters) continue;
      final remaining = math.max(0.0, maneuver.offset - match.offsetMeters);
      return (
        step: maneuver.step,
        distanceMeters: remaining * route.distanceMeters / path.length,
        position: path.pointAt(maneuver.offset),
      );
    }
    return null;
  }

  double get _remainingFraction {
    final match = _match;
    final path = _path;
    if (match == null || path == null || path.length <= 0) return 1;
    return (1 - match.offsetMeters / path.length).clamp(0, 1);
  }

  /// Every in-transit batch order (including the focused one), ranked by
  /// live distance from the rider — closest first. Empty unless
  /// [applyOrder] was called with more than one in-transit order in
  /// `batch`. The presentation layer renders this as a "stops" strip and
  /// numbered map pins so the rider can see and compare every remaining
  /// delivery at once, not just the one currently being navigated to.
  List<DeliveryStopInfo> get stops => _stops;
  List<DeliveryStopInfo> _stops = const <DeliveryStopInfo>[];

  /// The full batch passed into the last [applyOrder] call, kept so
  /// [updateRiderPosition] can re-rank [stops] as the rider moves
  /// without the caller needing to resupply it on every GPS tick.
  List<DeliveryOrder> _lastBatch = const <DeliveryOrder>[];

  LocationPhase get phase => _phase;
  LocationPhase _phase = LocationPhase.none;

  bool get showRecenterButton => _showRecenterButton;
  bool _showRecenterButton = false;

  bool get customerLocationApproximate => _customerLocationApproximate;
  bool _customerLocationApproximate = false;

  GeoBounds? get phaseBounds => _phaseBounds;
  GeoBounds? _phaseBounds;

  GeoPoint? get storePosition => _storePosition;
  GeoPoint? _storePosition;

  GeoPoint? get customerPosition => _customerPosition;
  GeoPoint? _customerPosition;

  /// Distance in metres from the rider to the active destination.
  /// `null` when either side is unknown.
  double? get distanceMeters {
    final distance = _distanceMeters;
    return _riderMode && distance != null
        ? distance * _remainingFraction
        : distance;
  }

  double? _distanceMeters;

  /// Ola's driving duration for the next stop, rounded up to minutes.
  int? get etaMinutes {
    final seconds = _routes.firstOrNull?.durationSeconds;
    return _riderMode && seconds != null
        ? (seconds * _remainingFraction / 60).ceil()
        : _etaMinutes;
  }

  int? _etaMinutes;

  String? _currentOrderId;
  GeoPoint? _routeOrigin;
  List<GeoPoint> _routeDestinations = const [];
  List<OlaRoute?> _routes = const [];
  int _routeRequest = 0;
  Timer? _routeRetry;

  static const double _riderMoveThresholdMeters = 5;
  static const double _routeRefetchThresholdMeters = 50;
  static const Duration _routeRetryDelay = Duration(seconds: 20);

  // ---------------------------------------------------------------------------
  // Public mutations
  // ---------------------------------------------------------------------------

  void setShowRecenterButton(bool value) {
    if (_showRecenterButton == value) return;
    _showRecenterButton = value;
    notifyListeners();
  }

  void setRiderMode(bool enabled) {
    if (_riderMode == enabled) return;
    _riderMode = enabled;
    _updateRoute();
    _updateMarkers();
    notifyListeners();
  }

  void updateGps(RiderGpsFix fix) {
    _fix = fix;
    _gpsExpired = false;
    _fixExpiry?.cancel();
    final remaining =
        const Duration(seconds: 35) - DateTime.now().difference(fix.timestamp);
    _fixExpiry = Timer(remaining, () {
      _gpsExpired = true;
      _match = null;
      _updateMarkers();
      notifyListeners();
    });
    updateRiderPosition(fix.position, fromGps: true);
  }

  void applyOrder(
    DeliveryOrder order,
    StoreInfo? store, {
    List<DeliveryOrder> batch = const <DeliveryOrder>[],
  }) {
    final bool orderChanged = _currentOrderId != order.orderId;
    _currentOrderId = order.orderId;
    _lastBatch = batch;

    GeoPoint? resolvedStore;
    final DeliveryAddress storeAddr = order.storeAddress;
    if (storeAddr.lat != null && storeAddr.lng != null) {
      resolvedStore = GeoPoint(storeAddr.lat!, storeAddr.lng!);
    } else if (store != null && store.isConfigured) {
      resolvedStore = GeoPoint(store.lat, store.lng);
    }

    GeoPoint? resolvedCustomer;
    bool customerLocationMissing = false;
    final DeliveryAddress customerAddr = order.customerAddress;
    if (customerAddr.lat != null && customerAddr.lng != null) {
      resolvedCustomer = GeoPoint(customerAddr.lat!, customerAddr.lng!);
    } else {
      customerLocationMissing = true;
      resolvedCustomer = null;
    }

    final LocationPhase nextPhase;
    switch (order.assignmentStatus) {
      case AssignmentStatus.assigned:
      case AssignmentStatus.accepted:
        nextPhase = resolvedStore == null
            ? LocationPhase.none
            : LocationPhase.toStore;
      case AssignmentStatus.inTransit:
        nextPhase = resolvedCustomer == null
            ? LocationPhase.none
            : LocationPhase.toCustomer;
      case AssignmentStatus.delivered:
      case AssignmentStatus.cancelled:
        nextPhase = LocationPhase.none;
    }

    _storePosition = resolvedStore;
    _customerPosition = resolvedCustomer;
    _customerLocationApproximate = customerLocationMissing;
    _phase = nextPhase;
    if (nextPhase == LocationPhase.none) _riderMode = false;

    _recomputeStops();
    _updateRoute();
    _updateMarkers();

    if (orderChanged) {
      _showRecenterButton = false;
    }

    notifyListeners();
  }

  void updateRiderPosition(GeoPoint? next, {bool fromGps = false}) {
    if (next != null && !next.isValid) return;
    final prev = _riderPosition;
    if (!fromGps) {
      _fix = null;
      _gpsExpired = false;
      _fixExpiry?.cancel();
    }
    if (_fix != null &&
        DateTime.now().difference(_fix!.timestamp) >
            const Duration(seconds: 35)) {
      _gpsExpired = true;
    }
    if (prev == next && !fromGps) return;
    if (!fromGps &&
        prev != null &&
        next != null &&
        Geo.distanceMeters(prev, next) < _riderMoveThresholdMeters)
      return;

    _riderPosition = next;
    _recomputeStops();
    _updateMatch();
    _offRouteFixes = _path != null && hasReliableGps && _match == null
        ? _offRouteFixes + 1
        : 0;
    _updateRoute();
    _updateMarkers();
    notifyListeners();
  }

  void _updateMarkers() {
    final match = _match;
    final raw = _gpsExpired ? null : _riderPosition;
    final turn = _riderMode ? nextTurn : null;
    _markers = {
      if (match != null)
        'rider': MarkerEntry(
          id: 'rider',
          position: match.position,
          bearing: match.bearing,
        )
      else if (raw != null)
        'rider': MarkerEntry(id: 'gps', position: raw),
      if (_storePosition case final store?)
        'store': MarkerEntry(id: 'store', position: store),
      if (_customerPosition case final customer?)
        'customer': MarkerEntry(id: 'customer', position: customer),
      if (turn != null)
        'maneuver': MarkerEntry(id: 'maneuver', position: turn.position),
      if (!_riderMode) ..._buildStopMarkers(),
    };
  }

  void _updateMatch() {
    _match = null;
    final path = _path;
    final raw = _riderPosition;
    if (path == null || raw == null || !hasReliableGps) return;
    final accuracy = _fix?.accuracyMeters ?? 18;
    final previous = _previousMatch;
    final prior = previous?.offsetMeters;
    final travel = previous == null
        ? 0.0
        : Geo.distanceMeters(raw, previous.position);
    _match = path.project(
      raw,
      withinMeters: (accuracy + 9).clamp(12, 43),
      minOffset: prior == null ? 0 : math.max(0, prior - 30),
      maxOffset: prior == null
          ? double.infinity
          : prior + math.max(42, travel + 35),
      preferredOffset: prior ?? 0,
      travelBearing: _fix?.travelBearing,
    );
    if (_match != null) _previousMatch = _match;
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  /// The ordered list of places the rider still has to physically go —
  /// the input to route-leg computation. Single-order trips (or the
  /// store-bound `toStore` phase, where there's only ever one shared
  /// pickup point) collapse to a single-element list, so the leg
  /// machinery below is exactly the old single-destination behavior in
  /// that case. During `toCustomer` with more than one in-transit
  /// order, this is the full nearest-neighbor sequence from [_stops].
  List<GeoPoint> get _plannedDestinations {
    switch (_phase) {
      case LocationPhase.toStore:
        final GeoPoint? store = _storePosition;
        return store == null ? const <GeoPoint>[] : <GeoPoint>[store];
      case LocationPhase.toCustomer:
        if (!_riderMode && _stops.length > 1) {
          return _stops
              .map((DeliveryStopInfo s) => s.position)
              .toList(growable: false);
        }
        final GeoPoint? customer = _customerPosition;
        return customer == null ? const <GeoPoint>[] : <GeoPoint>[customer];
      case LocationPhase.none:
        return const <GeoPoint>[];
    }
  }

  void _updateRoute() {
    final rider = _riderPosition;
    final destinations = _plannedDestinations;
    final destinationsChanged = !listEquals(_routeDestinations, destinations);
    if (rider == null || destinations.isEmpty || destinationsChanged) {
      _routeRequest++;
      _routeRetry?.cancel();
      _routeOrigin = null;
      _routeDestinations = destinations;
      _routes = const [];
      _fetching = false;
      _path = null;
      _match = null;
      _previousMatch = null;
      _maneuvers = const [];
      _offRouteFixes = 0;
      _routeUnavailable = false;
      _showRoutes();
    }
    _phaseBounds = _computePhaseBounds(rider, destinations);
    if (rider == null ||
        destinations.isEmpty ||
        _gpsExpired ||
        (_riderMode && _fetching))
      return;
    final last = _routeOrigin;
    if (last == null) {
      unawaited(_refreshRoute(rider, destinations));
      return;
    }
    final moved = Geo.distanceMeters(last, rider);
    if (_riderMode && _path != null) {
      final elapsed = DateTime.now().difference(_requestedAt!);
      if (_offRouteFixes >= 2 && moved >= 15 && elapsed.inSeconds >= 6) {
        unawaited(_refreshRoute(rider, destinations));
      }
    } else if (moved >= _routeRefetchThresholdMeters) {
      unawaited(_refreshRoute(rider, destinations));
    }
  }

  Future<void> _refreshRoute(
    GeoPoint rider,
    List<GeoPoint> destinations,
  ) async {
    _routeRetry?.cancel();
    final request = ++_routeRequest;
    _fetching = true;
    _requestedAt = DateTime.now();
    final sameDestinations = listEquals(_routeDestinations, destinations);
    _routeOrigin = rider;
    _routeDestinations = destinations;
    final points = [rider, ...destinations];
    final routes = await Future.wait([
      for (var i = 0; i < destinations.length; i++)
        if (i > 0 &&
            sameDestinations &&
            i < _routes.length &&
            _routes[i] != null)
          Future.value(_routes[i])
        else
          _getRoute(points[i], points[i + 1]),
    ]);
    if (request != _routeRequest) return;
    _fetching = false;
    _routes = routes;
    _path = routes.firstOrNull == null ? null : RoutePath(routes.first!.points);
    _previousMatch = null;
    _offRouteFixes = 0;
    _positionManeuvers();
    _updateMatch();
    _updateMarkers();
    _routeUnavailable = routes.any((route) => route == null);
    _showRoutes();
    _phaseBounds = _computePhaseBounds(_riderPosition, destinations);
    notifyListeners();
    if (_routeUnavailable) {
      _routeRetry = Timer(_routeRetryDelay, () {
        final latest = _riderPosition;
        if (latest != null && !_gpsExpired) {
          unawaited(_refreshRoute(latest, destinations));
          notifyListeners();
        }
      });
    }
  }

  Future<OlaRoute?> _getRoute(GeoPoint from, GeoPoint to) async {
    try {
      return await _routeLookup(from, to);
    } catch (_) {
      return null;
    }
  }

  void _positionManeuvers() {
    final path = _path;
    final route = _routes.firstOrNull;
    final next = <_PositionedManeuver>[];
    if (path != null && route != null && path.length > 0) {
      var last = 0.0;
      for (final step in route.steps) {
        final scaled = step.offsetMeters == null || route.distanceMeters <= 0
            ? null
            : step.offsetMeters! * path.length / route.distanceMeters;
        final fixed = path.project(
          step.position,
          withinMeters: 28,
          minOffset: scaled == null ? last : math.max(last, scaled - 160),
          preferredOffset: scaled ?? last,
          maxOffset: scaled == null ? double.infinity : scaled + 160,
        );
        if (fixed == null) continue;
        last = fixed.offsetMeters;
        if (!const {'depart', 'continue', 'straight'}.contains(step.maneuver)) {
          next.add((step: step, offset: last));
        }
      }
    }
    _maneuvers = next;
  }

  void _showRoutes() {
    _routeLines = [
      for (final route in _routes)
        if (route != null) route.points,
    ];
    final next = _routes.firstOrNull;
    _distanceMeters = next?.distanceMeters;
    _etaMinutes = next == null ? null : (next.durationSeconds / 60).ceil();
  }

  /// Road distance along the displayed route from the rider to this stop.
  double? roadDistanceToStop(int rank) {
    if (rank < 1 || rank > _routes.length) return null;
    var total = 0.0;
    for (final leg in _routes.take(rank)) {
      if (leg == null) return null;
      total += leg.distanceMeters;
    }
    return total;
  }

  @override
  void dispose() {
    _routeRequest++;
    _routeRetry?.cancel();
    _fixExpiry?.cancel();
    super.dispose();
  }

  /// Re-sequences [_lastBatch]'s in-transit orders into a real
  /// nearest-neighbor route from [_riderPosition] into [_stops] (item
  /// 8/9) — "closest stop first, then closest *from there*," not just a
  /// flat ranking by distance from one fixed point. Orders whose
  /// customer coordinates aren't geocoded yet are left out — there's
  /// nothing useful to plot or rank for them.
  void _recomputeStops() {
    final List<DeliveryOrder> inTransit = _lastBatch
        .where(
          (DeliveryOrder o) =>
              o.assignmentStatus == AssignmentStatus.inTransit &&
              o.customerPoint != null,
        )
        .toList();
    final List<DeliveryOrder> sequenced = DeliveryOrder.sequenceRoute(
      inTransit,
      _riderPosition,
    );

    final List<DeliveryStopInfo> next = <DeliveryStopInfo>[];
    for (int i = 0; i < sequenced.length; i++) {
      final DeliveryOrder order = sequenced[i];
      final GeoPoint position = order.customerPoint!;
      next.add(
        DeliveryStopInfo(
          order: order,
          position: position,
          rank: i + 1,
          isFocused: order.orderId == _currentOrderId,
          distanceMeters: _riderPosition == null
              ? null
              : Geo.distanceMeters(_riderPosition!, position),
        ),
      );
    }
    _stops = next;
  }

  Map<String, MarkerEntry> _buildStopMarkers() => {
    for (final stop in _stops)
      if (!stop.isFocused)
        'stop:${stop.order.orderId}': MarkerEntry(
          id: 'stop:${stop.order.orderId}',
          position: stop.position,
          rank: stop.rank,
        ),
  };

  /// Bounding box around the rider and every planned destination, so
  /// the camera can fit the *whole* route on screen when it's freshly
  /// computed (item: "rider can see what route they follow" at accept
  /// time) — not just the rider and the immediate next stop.
  GeoBounds? _computePhaseBounds(GeoPoint? rider, List<GeoPoint> destinations) {
    final List<GeoPoint> points = <GeoPoint>[
      ?rider,
      ...destinations,
      for (final line in _routeLines) ...line,
    ];
    if (points.isEmpty) return null;
    if (points.length == 1) return Geo.inflatePoint(points.first);

    double minLat = points.first.latitude;
    double maxLat = points.first.latitude;
    double minLng = points.first.longitude;
    double maxLng = points.first.longitude;
    for (final GeoPoint p in points.skip(1)) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    return GeoBounds(
      southwest: GeoPoint(minLat, minLng),
      northeast: GeoPoint(maxLat, maxLng),
    );
  }
}
