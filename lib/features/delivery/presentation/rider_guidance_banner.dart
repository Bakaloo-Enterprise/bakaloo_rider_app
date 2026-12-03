import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../application/active_delivery_map_controller.dart';

/// One instruction and one exit action, with delivery actions off-screen.
class RiderGuidanceBanner extends ConsumerWidget {
  const RiderGuidanceBanner({super.key, required this.onExit});

  static const background = Color(0xFF102447);

  final VoidCallback onExit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final map = ref.watch(activeDeliveryMapControllerProvider);
    final turn = map.nextTurn;
    final (IconData icon, String instruction, String detail) = switch (turn) {
      (step: final step, distanceMeters: final meters, position: _) => (
        _iconFor(step.maneuver),
        step.instruction,
        meters <= 15 ? 'Now' : 'In ${_distance(meters)}',
      ),
      _ when !map.hasReliableGps => (
        Icons.gps_not_fixed,
        'Waiting for GPS',
        'Looking for a precise fix',
      ),
      _ when map.routing && !map.isOnRoute => (
        Icons.sync,
        'Finding route',
        'Updating from your location',
      ),
      _ when map.isOnRoute && (map.distanceMeters ?? double.infinity) <= 15 => (
        Icons.location_on_outlined,
        'Destination ahead',
        'End Rider Mode when stopped',
      ),
      _ when map.routeUnavailable => (
        Icons.directions_off,
        'Route unavailable',
        'Waiting for Ola Maps',
      ),
      _ when !map.isOnRoute => (
        Icons.gps_not_fixed,
        'Position off route',
        'Checking your location',
      ),
      _ => (
        Icons.navigation_rounded,
        'Follow the blue route',
        map.hasManeuvers
            ? 'Stay on the marked road'
            : 'Turn details unavailable',
      ),
    };
    final destination = map.phase == LocationPhase.toStore
        ? 'Pickup'
        : 'Customer';
    final summaries = [
      destination,
      if (map.distanceMeters case final meters?) _distance(meters),
      if (map.etaMinutes case final minutes?) '$minutes min',
    ];

    return Material(
      color: background,
      borderRadius: BorderRadius.circular(18),
      elevation: 4,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Rider Mode',
                    style: TextStyle(
                      color: Color(0xFFD1E2FF),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: onExit,
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    minimumSize: const Size(72, 48),
                  ),
                  child: const Text('Turn off'),
                ),
              ],
            ),
            Row(
              children: [
                Icon(icon, color: Colors.white, size: 48),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        detail,
                        style: const TextStyle(
                          color: Color(0xFFD1E2FF),
                          fontSize: 14,
                        ),
                      ),
                      Text(
                        instruction,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              summaries.join('   •   '),
              style: const TextStyle(
                color: Color(0xFFD1E2FF),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _distance(double meters) {
    if (meters < 1000) return '${(meters / 10).round() * 10} m';
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }

  static IconData _iconFor(String maneuver) {
    if (maneuver.startsWith('roundabout') || maneuver.startsWith('rotary'))
      return Icons.roundabout_right;
    if (maneuver.startsWith('arrive')) return Icons.location_on_outlined;
    if (maneuver.contains('uturn') || maneuver.contains('u-turn'))
      return Icons.u_turn_right;
    if (maneuver.contains('left')) return Icons.turn_left;
    if (maneuver.contains('right')) return Icons.turn_right;
    return Icons.navigation_rounded;
  }
}
