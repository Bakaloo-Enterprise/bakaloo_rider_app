import '../network/api_client.dart';
import 'geo_point.dart';

class OlaRoute {
  const OlaRoute({
    required this.points,
    required this.distanceMeters,
    required this.durationSeconds,
    this.steps = const [],
  });

  final List<GeoPoint> points;
  final double distanceMeters;
  final double durationSeconds;
  final List<OlaRouteStep> steps;
}

class OlaRouteStep {
  const OlaRouteStep({
    required this.position,
    required this.instruction,
    required this.maneuver,
    required this.offsetMeters,
  });

  final GeoPoint position;
  final String instruction;
  final String maneuver;
  final double? offsetMeters;
}

/// The dashboard-managed Ola Maps integration shared with the customer app.
class OlaMapsService {
  OlaMapsService(this._client);

  final ApiClient _client;

  Future<String?> getStyleUrl() async {
    final data = await _get('style-url');
    final url = data['styleUrl'];
    if (data['configured'] != true || url is! String) return null;
    final uri = Uri.tryParse(url.trim());
    final base = Uri.parse(_client.baseUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.authority != base.authority ||
        uri.path != '${base.path}/maps/ola/style.json') {
      return null;
    }
    return uri.toString();
  }

  Future<OlaRoute?> getRoute(GeoPoint from, GeoPoint to) async {
    if (!from.isValid || !to.isValid) return null;
    if (from == to) {
      return OlaRoute(
        points: [from, to],
        distanceMeters: 0,
        durationSeconds: 0,
      );
    }
    final data = await _get('directions', {
      'originLat': from.latitude,
      'originLng': from.longitude,
      'destLat': to.latitude,
      'destLng': to.longitude,
    });
    final result = _map(data['result']);
    final rawPoints = result['points'];
    final distance = result['distanceMeters'];
    final duration = result['durationSeconds'];
    if (data['configured'] != true ||
        rawPoints is! List ||
        rawPoints.length < 2 ||
        distance is! num ||
        !distance.isFinite ||
        distance < 0 ||
        duration is! num ||
        !duration.isFinite ||
        duration < 0) {
      return null;
    }
    final points = <GeoPoint>[];
    for (final raw in rawPoints) {
      final point = _map(raw);
      final lat = point['lat'];
      final lng = point['lng'];
      if (lat is! num || lng is! num) return null;
      final coordinate = GeoPoint(lat.toDouble(), lng.toDouble());
      if (!coordinate.isValid) return null;
      points.add(coordinate);
    }
    return OlaRoute(
      points: List.unmodifiable(points),
      distanceMeters: distance.toDouble(),
      durationSeconds: duration.toDouble(),
      steps: _steps(result['steps']),
    );
  }

  static List<OlaRouteStep> _steps(Object? raw) {
    if (raw is! List) return const [];
    final steps = <OlaRouteStep>[];
    for (final entry in raw) {
      final step = _map(entry);
      final instruction = step['instruction'];
      final maneuver = step['maneuver'];
      final lat = step['lat'];
      final lng = step['lng'];
      final offset = step['offsetMeters'];
      if (instruction is! String ||
          instruction.trim().isEmpty ||
          maneuver is! String ||
          lat is! num ||
          lng is! num)
        continue;
      final position = GeoPoint(lat.toDouble(), lng.toDouble());
      if (!position.isValid) continue;
      steps.add(
        OlaRouteStep(
          position: position,
          instruction: instruction.trim(),
          maneuver: maneuver,
          offsetMeters: offset is num && offset.isFinite && offset >= 0
              ? offset.toDouble()
              : null,
        ),
      );
    }
    return List.unmodifiable(steps);
  }

  Future<String?> reverseGeocode(GeoPoint position) async {
    if (!position.isValid) return null;
    final data = await _get('reverse-geocode', {
      'lat': position.latitude,
      'lng': position.longitude,
    });
    final results = _map(data['result'])['results'];
    if (data['configured'] != true || results is! List || results.isEmpty) {
      return null;
    }
    final address = _map(results.first)['formatted_address'];
    return address is String && address.trim().isNotEmpty
        ? address.trim()
        : null;
  }

  Future<Map<String, dynamic>> _get(
    String endpoint, [
    Map<String, dynamic>? query,
  ]) async {
    final response = await _client.get(
      '/maps/ola/$endpoint',
      queryParameters: query,
      parseData: _map,
    );
    return response.data ?? const {};
  }

  static Map<String, dynamic> _map(Object? value) =>
      value is Map<String, dynamic> ? value : const {};
}
