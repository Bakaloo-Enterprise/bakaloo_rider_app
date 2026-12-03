import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../../core/maps/geo_bounds.dart';
import '../../../core/maps/geo_point.dart';
import '../../../core/maps/marker_assets.dart';
import '../../../core/providers.dart';
import '../application/active_delivery_map_controller.dart';
import 'camera_director.dart';

/// Renders Bakaloo's Ola vector style with native route and pin layers.
class OlaDeliveryMap extends ConsumerWidget {
  const OlaDeliveryMap({super.key, required this.orderId});

  final String orderId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(olaMapStyleProvider);
    final state = ref.watch(activeDeliveryMapControllerProvider);
    if (style.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    return switch (style) {
      AsyncData(:final value) when value != null => _OlaMapView(
        key: ValueKey(value),
        styleUrl: value,
        orderId: orderId,
        map: state,
        markers: state.markers,
        routeLines: state.routeLines,
        bounds: state.phaseBounds,
        phase: state.phase,
        gpsReady: state.hasReliableGps,
        riderMode: state.riderMode,
        followTarget: state.cameraTarget,
        routeBearing: state.routeBearing,
        routeUnavailable: state.routeUnavailable,
        showRecenter: state.showRecenterButton,
        onRetry: () => ref.invalidate(olaMapStyleProvider),
      ),
      _ => _MapUnavailable(onRetry: () => ref.invalidate(olaMapStyleProvider)),
    };
  }
}

class _OlaMapView extends StatefulWidget {
  const _OlaMapView({
    super.key,
    required this.styleUrl,
    required this.orderId,
    required this.map,
    required this.markers,
    required this.routeLines,
    required this.bounds,
    required this.phase,
    required this.gpsReady,
    required this.riderMode,
    required this.followTarget,
    required this.routeBearing,
    required this.routeUnavailable,
    required this.showRecenter,
    required this.onRetry,
  });

  final String styleUrl;
  final String orderId;
  final ActiveDeliveryMapController map;
  final Map<String, MarkerEntry> markers;
  final List<List<GeoPoint>> routeLines;
  final GeoBounds? bounds;
  final LocationPhase phase;
  final bool gpsReady;
  final bool riderMode;
  final GeoPoint? followTarget;
  final double? routeBearing;
  final bool routeUnavailable;
  final bool showRecenter;
  final VoidCallback onRetry;

  @override
  State<_OlaMapView> createState() => _OlaMapViewState();
}

class _OlaMapViewState extends State<_OlaMapView> {
  static const _routeSource = 'bakaloo-delivery-route';
  static const _pinsSource = 'bakaloo-delivery-pins';
  static const _pitch = 48.0;
  static const _defaultTarget = GeoPoint(22.5726, 88.3639);

  final _camera = CameraDirector();
  final Set<String> _images = {};
  MapLibreMapController? _controller;
  Timer? _loadTimeout;
  bool _ready = false;
  bool _failed = false;
  bool _syncRunning = false;
  bool _syncAgain = false;
  bool _firstGpsFit = true;
  bool _routeFit = true;
  bool _tilted = true;
  Offset? _touchStart;

  @override
  void initState() {
    super.initState();
    _loadTimeout = Timer(const Duration(seconds: 20), _fail);
  }

  @override
  void didUpdateWidget(covariant _OlaMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phase != widget.phase ||
        oldWidget.orderId != widget.orderId ||
        oldWidget.riderMode != widget.riderMode) {
      _camera.resetPhaseFit();
      _firstGpsFit = true;
      _routeFit = true;
    }
    if (!identical(oldWidget.markers, widget.markers) ||
        !identical(oldWidget.routeLines, widget.routeLines)) {
      unawaited(_syncLayers());
    }
    if (oldWidget.bounds != widget.bounds ||
        oldWidget.followTarget != widget.followTarget ||
        oldWidget.routeBearing != widget.routeBearing ||
        !_camera.hasFittedForPhase) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_fitWhenNeeded());
      });
    }
  }

  @override
  void dispose() {
    _loadTimeout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return _MapUnavailable(onRetry: widget.onRetry);

    final seed =
        widget.map.riderPosition ??
        widget.map.storePosition ??
        widget.map.customerPosition ??
        _defaultTarget;
    return Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          onPointerDown: (event) => _touchStart ??= event.position,
          onPointerUp: (_) => _touchStart = null,
          onPointerCancel: (_) => _touchStart = null,
          onPointerMove: (event) {
            final start = _touchStart;
            if (!widget.riderMode &&
                start != null &&
                (event.position - start).distance > 8) {
              _camera.onUserPan();
              widget.map.setShowRecenterButton(true);
            }
          },
          child: MapLibreMap(
            styleString: widget.styleUrl,
            initialCameraPosition: CameraPosition(
              target: _latLng(seed),
              zoom: 16,
              tilt: _pitch,
            ),
            annotationOrder: const [],
            minMaxZoomPreference: const MinMaxZoomPreference(3, 20),
            compassEnabled: false,
            trackCameraPosition: true,
            scrollGesturesEnabled: !widget.riderMode,
            rotateGesturesEnabled: !widget.riderMode,
            tiltGesturesEnabled: !widget.riderMode,
            zoomGesturesEnabled: !widget.riderMode,
            doubleClickZoomEnabled: !widget.riderMode,
            attributionButtonPosition: AttributionButtonPosition.bottomLeft,
            onMapCreated: (controller) => _controller = controller,
            onStyleLoadedCallback: () => unawaited(_prepareStyle()),
          ),
        ),
        if (!_ready) const Center(child: CircularProgressIndicator()),
        if (_ready)
          Positioned(
            left: 42,
            bottom: 8,
            child: Material(
              borderRadius: BorderRadius.circular(4),
              color: Colors.white,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Text('Ola Maps', style: TextStyle(fontSize: 11)),
              ),
            ),
          ),
        if (_ready && !widget.riderMode)
          Positioned(
            bottom: 14,
            right: 14,
            child: Column(
              children: [
                if (widget.showRecenter)
                  IconButton.filledTonal(
                    tooltip: 'Recenter map',
                    onPressed: () => unawaited(_fit(force: true)),
                    icon: const Icon(Icons.my_location),
                  ),
                TextButton(
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: _toggleTilt,
                  child: Text(_tilted ? '2D' : '3D'),
                ),
              ],
            ),
          ),
        if (_ready &&
            !widget.riderMode &&
            (!widget.gpsReady || widget.routeUnavailable))
          Positioned(
            left: 12,
            bottom: 43,
            child: Material(
              borderRadius: BorderRadius.circular(8),
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  widget.gpsReady
                      ? 'Road route unavailable'
                      : 'Waiting for precise GPS',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _fail() {
    if (mounted && !_failed) setState(() => _failed = true);
  }

  Future<void> _prepareStyle() async {
    final controller = _controller;
    if (controller == null || !mounted || _failed) return;
    try {
      _images.clear();
      await controller.addGeoJsonSource(_routeSource, _collection([]));
      await controller.addLineLayer(
        _routeSource,
        'bakaloo-route-outline',
        const LineLayerProperties(
          lineColor: '#ffffff',
          lineWidth: 9,
          lineCap: 'round',
          lineJoin: 'round',
        ),
      );
      await controller.addLineLayer(
        _routeSource,
        'bakaloo-route-line',
        const LineLayerProperties(
          lineColor: '#1967e8',
          lineWidth: 5,
          lineCap: 'round',
          lineJoin: 'round',
        ),
      );
      await controller.addGeoJsonSource(_pinsSource, _collection([]));
      await controller.addSymbolLayer(
        _pinsSource,
        'bakaloo-delivery-symbols',
        const SymbolLayerProperties(
          iconImage: ['get', 'icon'],
          iconSize: 0.55,
          iconAllowOverlap: true,
          iconIgnorePlacement: true,
          iconPitchAlignment: 'viewport',
          iconRotationAlignment: 'map',
          iconRotate: ['get', 'bearing'],
        ),
      );
      if (!mounted || _failed) return;
      _loadTimeout?.cancel();
      setState(() => _ready = true);
      await _syncLayers();
      await _fitWhenNeeded();
    } catch (_) {
      _fail();
    }
  }

  Future<void> _syncLayers() async {
    final controller = _controller;
    if (!_ready || _failed || controller == null) return;
    _syncAgain = true;
    if (_syncRunning) return;
    _syncRunning = true;
    try {
      while (mounted && _syncAgain) {
        _syncAgain = false;
        final markers = widget.markers.values.toList(growable: false);
        final lines = widget.routeLines;
        for (final marker in markers) {
          final icon = _pinName(marker);
          if (_images.contains(icon)) continue;
          final image = await renderMapPin(marker.id, rank: marker.rank);
          if (!mounted) return;
          await controller.addImage(icon, image);
          _images.add(icon);
        }
        if (!mounted) return;
        await controller.setGeoJsonSource(
          _pinsSource,
          _collection([
            for (final marker in markers)
              _feature('Point', _coordinates(marker.position), {
                'icon': _pinName(marker),
                'bearing': marker.bearing ?? 0.0,
              }),
          ]),
        );
        if (!mounted) return;
        await controller.setGeoJsonSource(
          _routeSource,
          _collection([
            for (final line in lines)
              _feature('LineString', line.map(_coordinates).toList(), const {}),
          ]),
        );
      }
    } catch (_) {
      _fail();
    } finally {
      _syncRunning = false;
    }
  }

  String _pinName(MarkerEntry marker) => marker.rank == null
      ? 'bakaloo-pin-${marker.id}'
      : 'bakaloo-stop-${marker.rank}';

  Future<void> _fitWhenNeeded() async {
    if (widget.riderMode) {
      await _followRider();
      return;
    }
    if (_camera.hasFittedForPhase &&
        !(_firstGpsFit && widget.gpsReady) &&
        !(_routeFit && widget.routeLines.isNotEmpty)) {
      return;
    }
    await _fit();
  }

  Future<void> _followRider() async {
    final controller = _controller;
    final target = widget.followTarget;
    if (!_ready || _failed || controller == null || target == null) return;
    final bearing =
        widget.routeBearing ?? controller.cameraPosition?.bearing ?? 0;
    final position = CameraPosition(
      target: _latLng(target),
      zoom: 17.2,
      tilt: 46,
      bearing: bearing,
    );
    final update = CameraUpdate.newCameraPosition(position);
    try {
      if (MediaQuery.disableAnimationsOf(context)) {
        await controller.moveCamera(update);
      } else {
        await controller.animateCamera(
          update,
          duration: const Duration(milliseconds: 360),
        );
      }
    } catch (_) {
      // The map can be disposed while the native camera transition is queued.
    }
  }

  Future<void> _fit({bool force = false}) async {
    final controller = _controller;
    final bounds = widget.bounds;
    if (!_ready || _failed || controller == null || bounds == null) return;
    if (!force && !_camera.shouldAutoFit(DateTime.now())) return;
    _camera.recordFit(recenter: force);
    if (widget.gpsReady) _firstGpsFit = false;
    if (widget.routeLines.isNotEmpty) _routeFit = false;
    if (force) widget.map.setShowRecenterButton(false);

    final height = context.size?.height ?? 320;
    final padding = math.min(54.0, height / 5);
    try {
      await controller.moveCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: _latLng(bounds.southwest),
            northeast: _latLng(bounds.northeast),
          ),
          top: padding * 1.5,
          left: padding,
          right: padding,
          bottom: padding,
        ),
      );
      if (!mounted || !_tilted || !_camera.shouldAutoFit(DateTime.now()))
        return;
      await controller.animateCamera(
        CameraUpdate.tiltTo(_pitch),
        duration: _camera.animationDuration,
      );
    } catch (_) {
      if (mounted) _camera.resetPhaseFit();
    }
  }

  Future<void> _toggleTilt() async {
    final controller = _controller;
    if (controller == null) return;
    setState(() => _tilted = !_tilted);
    try {
      final position = controller.cameraPosition;
      final update = _tilted && position != null && position.zoom < 16.5
          ? CameraUpdate.newCameraPosition(
              CameraPosition(
                target: position.target,
                zoom: 16.5,
                bearing: position.bearing,
                tilt: _pitch,
              ),
            )
          : CameraUpdate.tiltTo(_tilted ? _pitch : 0);
      await controller.animateCamera(update);
    } catch (_) {
      if (mounted) setState(() => _tilted = !_tilted);
    }
  }

  static LatLng _latLng(GeoPoint p) => LatLng(p.latitude, p.longitude);

  static List<double> _coordinates(GeoPoint p) => [p.longitude, p.latitude];

  static Map<String, dynamic> _collection(
    List<Map<String, dynamic>> features,
  ) => {'type': 'FeatureCollection', 'features': features};

  static Map<String, dynamic> _feature(
    String type,
    Object coordinates,
    Map<String, dynamic> properties,
  ) => {
    'type': 'Feature',
    'geometry': {'type': type, 'coordinates': coordinates},
    'properties': properties,
  };
}

class _MapUnavailable extends StatelessWidget {
  const _MapUnavailable({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Ola Maps is unavailable'),
        TextButton(onPressed: onRetry, child: const Text('Retry map')),
      ],
    ),
  );
}
