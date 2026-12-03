import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Renders the rider, store and delivery pins for the native map style.
Future<Uint8List> renderMapPin(String role, {int? rank}) async {
  final (Color fill, Color foreground, IconData? glyph) = switch (role) {
    'rider' => (AppColors.mapBlue, Colors.white, Icons.navigation_rounded),
    'maneuver' => (AppColors.mapBlue, Colors.white, Icons.diamond_outlined),
    'gps' => (AppColors.muted, Colors.white, Icons.circle),
    'store' => (Colors.white, AppColors.charcoal, Icons.storefront),
    'customer' => (AppColors.charcoal, Colors.white, Icons.home),
    _ => (Colors.white, AppColors.charcoal, null),
  };

  const size = 64;
  const center = Offset(32, 32);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawCircle(center, 30, Paint()..color = foreground);
  canvas.drawCircle(center, 27, Paint()..color = fill);

  final painter = TextPainter(
    text: TextSpan(
      text: glyph == null ? '$rank' : String.fromCharCode(glyph.codePoint),
      style: TextStyle(
        color: foreground,
        fontSize: 30,
        fontWeight: glyph == null ? FontWeight.bold : null,
        fontFamily: glyph?.fontFamily,
        package: glyph?.fontPackage,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(canvas, center - Offset(painter.width / 2, painter.height / 2));
  painter.dispose();

  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(size, size);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}
