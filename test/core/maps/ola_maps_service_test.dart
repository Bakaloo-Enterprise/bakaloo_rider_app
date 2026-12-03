import 'package:bakaloo_rider_app/core/config/env.dart';
import 'package:bakaloo_rider_app/core/maps/geo_point.dart';
import 'package:bakaloo_rider_app/core/maps/ola_maps_service.dart';
import 'package:bakaloo_rider_app/core/network/api_client.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ApiClient client;
  late OlaMapsService service;
  late RequestOptions request;
  const from = GeoPoint(22.57, 88.36);
  const to = GeoPoint(22.58, 88.35);

  setUp(() {
    client = ApiClient.unauthenticated(Env.current);
    service = OlaMapsService(client);
    addTearDown(() => client.dio.close(force: true));
  });

  void respondWith(Map<String, dynamic> data) {
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          request = options;
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {'success': true, 'data': data},
            ),
          );
        },
      ),
    );
  }

  test('loads the backend-issued Ola vector style URL', () async {
    const url =
        'https://api.bakaloo.in/api/v1/maps/ola/style.json?style=default-light-standard';
    respondWith({'configured': true, 'styleUrl': url});
    expect(await service.getStyleUrl(), url);
    expect(request.uri.path, '/api/v1/maps/ola/style-url');
  });

  test('declines a style outside the production Ola proxy', () async {
    respondWith({
      'configured': true,
      'styleUrl': 'https://example.com/style.json',
    });
    expect(await service.getStyleUrl(), isNull);
  });

  test(
    'uses production directions geometry, road distance and duration',
    () async {
      respondWith({
        'configured': true,
        'result': {
          'points': [
            {'lat': from.latitude, 'lng': from.longitude},
            {'lat': to.latitude, 'lng': to.longitude},
          ],
          'distanceMeters': 2700,
          'durationSeconds': 311,
        },
      });
      final route = await service.getRoute(from, to);
      expect(request.uri.path, '/api/v1/maps/ola/directions');
      expect(request.queryParameters, {
        'originLat': 22.57,
        'originLng': 88.36,
        'destLat': 22.58,
        'destLng': 88.35,
      });
      expect(route?.points, [from, to]);
      expect(route?.distanceMeters, 2700);
      expect(route?.durationSeconds, 311);
      expect(route?.steps, isEmpty);
    },
  );

  test(
    'keeps documented Ola maneuvers and drops invalid coordinates',
    () async {
      respondWith({
        'configured': true,
        'result': {
          'points': [
            {'lat': from.latitude, 'lng': from.longitude},
            {'lat': to.latitude, 'lng': to.longitude},
          ],
          'distanceMeters': 1300,
          'durationSeconds': 160,
          'steps': [
            {
              'instruction': 'Turn right onto the main road',
              'maneuver': 'turn-right',
              'lat': to.latitude,
              'lng': to.longitude,
              'offsetMeters': 550,
            },
            {
              'instruction': 'Invalid point',
              'maneuver': 'turn-left',
              'lat': 950,
              'lng': 88,
            },
          ],
        },
      });
      final step = (await service.getRoute(from, to))!.steps.single;
      expect(step.position, to);
      expect(step.instruction, 'Turn right onto the main road');
      expect(step.offsetMeters, 550);
    },
  );

  test(
    'rejects invalid route geometry even when metrics are present',
    () async {
      respondWith({
        'configured': true,
        'result': {
          'points': [
            {'lat': 122.57, 'lng': 88.36},
            {'lat': to.latitude, 'lng': to.longitude},
          ],
          'distanceMeters': 2700,
          'durationSeconds': 311,
        },
      });
      expect(await service.getRoute(from, to), isNull);
    },
  );

  test('reverse geocodes through the same API', () async {
    respondWith({
      'configured': true,
      'result': {
        'results': [
          {'formatted_address': ' Kolkata, West Bengal '},
        ],
      },
    });
    expect(await service.reverseGeocode(from), 'Kolkata, West Bengal');
    expect(request.uri.path, '/api/v1/maps/ola/reverse-geocode');
    expect(request.queryParameters, {'lat': 22.57, 'lng': 88.36});
  });
}
