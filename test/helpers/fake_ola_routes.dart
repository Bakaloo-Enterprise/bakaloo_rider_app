import 'package:bakaloo_rider_app/core/maps/geo.dart';
import 'package:bakaloo_rider_app/core/maps/geo_point.dart';
import 'package:bakaloo_rider_app/core/maps/ola_maps_service.dart';

Future<OlaRoute> fakeOlaRoute(GeoPoint from, GeoPoint to) async => OlaRoute(
  points: [from, to],
  distanceMeters: Geo.distanceMeters(from, to),
  durationSeconds: 481,
);
