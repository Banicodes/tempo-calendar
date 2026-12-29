import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/forest_store.dart';
import 'tempo_theme.dart';

/// Custom-painted vector tree supporting all 12 species shapes,
/// 4 growth stages (progress 0.0 -> 1.0), and withered state.
class TreeIllustration extends StatelessWidget {
  final TreeSpecies species;
  final double progress; // 0.0 .. 1.0
  final bool withered;
  final double size;
  final bool showSoil;

  const TreeIllustration({
    super.key,
    required this.species,
    this.progress = 1.0,
    this.withered = false,
    this.size = 110,
    this.showSoil = true,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _TreePainter(
          species: species,
          progress: progress.clamp(0.0, 1.0),
          withered: withered,
          showSoil: showSoil,
        ),
      ),
    );
  }
}

class _TreePainter extends CustomPainter {
  final TreeSpecies species;
  final double progress;
  final bool withered;
  final bool showSoil;

  _TreePainter({
    required this.species,
    required this.progress,
    required this.withered,
    required this.showSoil,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w * 0.5;
    final baseY = h * (showSoil ? 0.80 : 0.88);

    // Optional soft ground / soil mound
    if (showSoil) {
      final shadowPaint = Paint()..color = Colors.black.withOpacity(0.10);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(cx, baseY + h * 0.06), width: w * 0.56, height: h * 0.11),
        shadowPaint,
      );
      final soilPaint = Paint()..color = withered ? const Color(0xFF6B7280) : const Color(0xFF92400E);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(cx, baseY + h * 0.02), width: w * 0.44, height: h * 0.10),
        soilPaint,
      );
      final grassPaint = Paint()..color = withered ? const Color(0xFF9CA3AF) : const Color(0xFF22C55E).withOpacity(0.55);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(cx, baseY + h * 0.01), width: w * 0.36, height: h * 0.06),
        grassPaint,
      );
    }

    final primary = withered ? const Color(0xFF9CA3AF) : species.canopyPrimary;
    final secondary = withered ? const Color(0xFFD1D5DB) : species.canopySecondary;
    final trunk = withered ? const Color(0xFF4B5563) : species.trunkColor;

    // Stage 1: Tiny Sprout (0.0 -> 0.24)
    if (progress < 0.24 && !withered) {
      final stemH = h * (0.14 + progress * 0.45);
      final stemPaint = Paint()
        ..color = const Color(0xFF16A34A)
        ..strokeWidth = w * 0.045
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cx, baseY), Offset(cx, baseY - stemH), stemPaint);

      final leafPaint = Paint()..color = secondary;
      canvas.save();
      canvas.translate(cx - w * 0.07, baseY - stemH * 0.85);
      canvas.rotate(-0.6);
      canvas.drawOval(Rect.fromCenter(center: Offset.zero, width: w * 0.16, height: h * 0.08), leafPaint);
      canvas.restore();

      canvas.save();
      canvas.translate(cx + w * 0.07, baseY - stemH * 0.85);
      canvas.rotate(0.6);
      canvas.drawOval(Rect.fromCenter(center: Offset.zero, width: w * 0.16, height: h * 0.08), Paint()..color = primary);
      canvas.restore();
      return;
    }

    // Scale smoothly from sapling (0.58) to full tree (1.0)
    final growthScale = withered ? 0.82 : (0.58 + (progress.clamp(0.24, 1.0) - 0.24) / 0.76 * 0.42);
    final trunkW = w * 0.095 * growthScale;
    final trunkH = h * 0.34 * growthScale;

    // Draw Withered bare branches
    if (withered) {
      final branchPaint = Paint()
        ..color = trunk
        ..strokeWidth = trunkW * 0.75
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cx, baseY), Offset(cx, baseY - trunkH * 1.45), branchPaint);
      branchPaint.strokeWidth = trunkW * 0.42;
      canvas.drawLine(Offset(cx, baseY - trunkH * 0.85), Offset(cx - w * 0.18, baseY - trunkH * 1.25), branchPaint);
      canvas.drawLine(Offset(cx, baseY - trunkH * 0.95), Offset(cx + w * 0.20, baseY - trunkH * 1.38), branchPaint);
      canvas.drawLine(Offset(cx, baseY - trunkH * 1.22), Offset(cx - w * 0.10, baseY - trunkH * 1.56), branchPaint);
      return;
    }

    // Draw trunk
    if (!const {'lotus', 'bamboo', 'cactus', 'mushroom', 'cake', 'clover', 'flytrap'}.contains(species.shape)) {
      final trunkRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(cx - trunkW * 0.5, baseY - trunkH, trunkW, trunkH + h * 0.02),
        Radius.circular(trunkW * 0.35),
      );
      canvas.drawRRect(trunkRect, Paint()..color = trunk);
    }

    final canopyCenterY = baseY - trunkH - h * 0.14 * growthScale;
    final p1 = Paint()..color = primary;
    final p2 = Paint()..color = secondary;

    switch (species.shape) {
      case 'pine':
      case 'cedar':
        for (var i = 0; i < 3; i++) {
          final layerScale = 1.0 - i * 0.22;
          final layerBottom = baseY - trunkH * 0.55 - i * h * 0.14 * growthScale;
          final layerH = h * 0.26 * growthScale * layerScale;
          final layerW = w * 0.54 * growthScale * layerScale;
          final path = Path()
            ..moveTo(cx, layerBottom - layerH)
            ..lineTo(cx - layerW * 0.5, layerBottom)
            ..lineTo(cx + layerW * 0.5, layerBottom)
            ..close();
          canvas.drawPath(path, i.isEven ? p1 : p2);
        }
        if (species.shape == 'cedar') {
          // Starlight sparkles
          final starPaint = Paint()..color = const Color(0xFFFEF08A);
          canvas.drawCircle(Offset(cx - w * 0.12 * growthScale, canopyCenterY + h * 0.06), w * 0.022, starPaint);
          canvas.drawCircle(Offset(cx + w * 0.10 * growthScale, canopyCenterY - h * 0.02), w * 0.02, starPaint);
          canvas.drawCircle(Offset(cx, canopyCenterY - h * 0.22 * growthScale), w * 0.028, starPaint);
        }
        break;

      case 'cypress':
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(cx, baseY - trunkH - h * 0.18 * growthScale),
            width: w * 0.28 * growthScale,
            height: h * 0.56 * growthScale,
          ),
          p1,
        );
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(cx - w * 0.03, baseY - trunkH - h * 0.22 * growthScale),
            width: w * 0.14 * growthScale,
            height: h * 0.42 * growthScale,
          ),
          p2,
        );
        break;

      case 'sakura':
        final r = w * 0.20 * growthScale;
        canvas.drawCircle(Offset(cx - r * 0.72, canopyCenterY + r * 0.2), r * 0.9, p1);
        canvas.drawCircle(Offset(cx + r * 0.72, canopyCenterY + r * 0.2), r * 0.85, p1);
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.35), r * 1.05, p2);
        canvas.drawCircle(Offset(cx - r * 0.25, canopyCenterY - r * 0.1), r * 0.65, Paint()..color = primary.withOpacity(0.55));
        // Floating blossom petals
        canvas.drawCircle(Offset(cx - w * 0.26, baseY - h * 0.18), w * 0.024, p2);
        canvas.drawCircle(Offset(cx + w * 0.25, baseY - h * 0.24), w * 0.020, p1);
        break;

      case 'willow':
        final r = w * 0.22 * growthScale;
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.1), r, p1);
        final frondPaint = Paint()
          ..color = secondary
          ..strokeWidth = w * 0.032 * growthScale
          ..strokeCap = StrokeCap.round;
        for (var i = -3; i <= 3; i++) {
          final fx = cx + i * w * 0.068 * growthScale;
          canvas.drawLine(
            Offset(fx, canopyCenterY + r * 0.1),
            Offset(fx + i * 2.0, baseY - h * 0.08 * growthScale),
            frondPaint,
          );
        }
        break;

      case 'lotus':
        // Water ripple
        canvas.drawOval(
          Rect.fromCenter(center: Offset(cx, baseY - h * 0.02), width: w * 0.50 * growthScale, height: h * 0.14 * growthScale),
          Paint()..color = const Color(0xFF0EA5E9).withOpacity(0.35),
        );
        // Petals fanning out
        for (var i = -2; i <= 2; i++) {
          canvas.save();
          canvas.translate(cx, baseY - h * 0.08);
          canvas.rotate(i * 0.42);
          canvas.drawOval(
            Rect.fromCenter(center: Offset(0, -h * 0.18 * growthScale), width: w * 0.15 * growthScale, height: h * 0.34 * growthScale),
            i == 0 ? p2 : p1,
          );
          canvas.restore();
        }
        canvas.drawCircle(Offset(cx, baseY - h * 0.18 * growthScale), w * 0.065 * growthScale, Paint()..color = const Color(0xFFFDE047));
        break;

      case 'bamboo':
        final stalkPaint = Paint()
          ..color = trunk
          ..strokeWidth = w * 0.062 * growthScale
          ..strokeCap = StrokeCap.round;
        final offsets = [-0.14, 0.0, 0.14];
        final heights = [0.46, 0.62, 0.52];
        for (var i = 0; i < 3; i++) {
          final x = cx + w * offsets[i] * growthScale;
          final topY = baseY - h * heights[i] * growthScale;
          canvas.drawLine(Offset(x, baseY), Offset(x, topY), stalkPaint);
          // Nodes
          for (var n = 1; n <= 3; n++) {
            final ny = baseY - (baseY - topY) * (n / 4);
            canvas.drawLine(
              Offset(x - w * 0.04, ny),
              Offset(x + w * 0.04, ny),
              Paint()..color = const Color(0xFF14532D)..strokeWidth = 1.6,
            );
          }
          canvas.drawOval(
            Rect.fromCenter(center: Offset(x + w * 0.07, topY + h * 0.04), width: w * 0.16 * growthScale, height: h * 0.07 * growthScale),
            p1,
          );
        }
        break;

      case 'worldtree':
        // Golden halo
        canvas.drawCircle(
          Offset(cx, canopyCenterY),
          w * 0.34 * growthScale,
          Paint()..color = const Color(0xFFFDE047).withOpacity(0.22),
        );
        final r = w * 0.23 * growthScale;
        canvas.drawCircle(Offset(cx - r * 0.78, canopyCenterY + r * 0.18), r * 0.85, p1);
        canvas.drawCircle(Offset(cx + r * 0.78, canopyCenterY + r * 0.18), r * 0.85, p1);
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.30), r * 1.1, p2);
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.12), r * 0.52, Paint()..color = Colors.white.withOpacity(0.35));
        break;

      case 'palm':
        final frondP = Paint()
          ..color = primary
          ..strokeWidth = w * 0.055 * growthScale
          ..strokeCap = StrokeCap.round;
        final topY = baseY - trunkH;
        for (final ang in const [-2.4, -1.9, -1.2, -0.5, 0.2, 0.8]) {
          final ex = cx + math.cos(ang) * w * 0.30 * growthScale;
          final ey = topY + math.sin(ang) * h * 0.22 * growthScale;
          canvas.drawLine(Offset(cx, topY), Offset(ex, ey), frondP);
        }
        canvas.drawCircle(Offset(cx - w * 0.05, topY + h * 0.04), w * 0.045 * growthScale, p2);
        canvas.drawCircle(Offset(cx + w * 0.05, topY + h * 0.04), w * 0.045 * growthScale, p2);
        break;

      case 'cactus':
        final bodyW = w * 0.18 * growthScale;
        final bodyH = h * 0.50 * growthScale;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(cx - bodyW * 0.5, baseY - bodyH, bodyW, bodyH), Radius.circular(bodyW * 0.5)),
          p1,
        );
        // Left & right arms
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(cx - bodyW * 1.4, baseY - bodyH * 0.72, bodyW * 0.65, bodyH * 0.34),
            Radius.circular(bodyW * 0.3),
          ),
          p1,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(cx + bodyW * 0.75, baseY - bodyH * 0.58, bodyW * 0.65, bodyH * 0.30),
            Radius.circular(bodyW * 0.3),
          ),
          p1,
        );
        // Top desert flower
        canvas.drawCircle(Offset(cx, baseY - bodyH - h * 0.02), w * 0.065 * growthScale, p2);
        break;

      case 'flower':
        final r = w * 0.11 * growthScale;
        final fy = baseY - trunkH - h * 0.06 * growthScale;
        for (var i = 0; i < 6; i++) {
          final a = i * math.pi / 3;
          canvas.drawCircle(Offset(cx + math.cos(a) * r * 1.15, fy + math.sin(a) * r * 1.15), r * 0.92, p1);
        }
        canvas.drawCircle(Offset(cx, fy), r * 0.85, p2);
        break;

      case 'mushroom':
        final stemW = w * 0.18 * growthScale;
        final stemH = h * 0.28 * growthScale;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(cx - stemW * 0.5, baseY - stemH, stemW, stemH), Radius.circular(stemW * 0.3)),
          Paint()..color = trunk,
        );
        final capRect = Rect.fromCenter(
          center: Offset(cx, baseY - stemH - h * 0.02),
          width: w * 0.58 * growthScale,
          height: h * 0.34 * growthScale,
        );
        canvas.drawArc(capRect, math.pi, math.pi, true, p1);
        // Spots
        canvas.drawCircle(Offset(cx - w * 0.12 * growthScale, baseY - stemH - h * 0.09 * growthScale), w * 0.036 * growthScale, p2);
        canvas.drawCircle(Offset(cx + w * 0.10 * growthScale, baseY - stemH - h * 0.11 * growthScale), w * 0.032 * growthScale, p2);
        canvas.drawCircle(Offset(cx, baseY - stemH - h * 0.05 * growthScale), w * 0.026 * growthScale, p2);
        break;

      case 'cake':
        final bW = w * 0.54 * growthScale;
        final bH = h * 0.18 * growthScale;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(cx - bW * 0.5, baseY - bH, bW, bH), const Radius.circular(6)),
          p1,
        );
        final tW = w * 0.38 * growthScale;
        final tH = h * 0.16 * growthScale;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(cx - tW * 0.5, baseY - bH - tH, tW, tH), const Radius.circular(6)),
          Paint()..color = trunk,
        );
        // Frosting & berry topper
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(cx - tW * 0.52, baseY - bH - tH, tW * 1.04, tH * 0.32), const Radius.circular(6)),
          p2,
        );
        canvas.drawCircle(Offset(cx, baseY - bH - tH - h * 0.04 * growthScale), w * 0.055 * growthScale, p2);
        break;

      case 'treehouse':
        final r = w * 0.22 * growthScale;
        canvas.drawCircle(Offset(cx - r * 0.72, canopyCenterY + r * 0.15), r * 0.85, p1);
        canvas.drawCircle(Offset(cx + r * 0.72, canopyCenterY + r * 0.15), r * 0.85, p1);
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.32), r * 1.0, p1);
        // Cozy wooden cabin nestled in canopy
        final cabW = w * 0.26 * growthScale;
        final cabH = h * 0.18 * growthScale;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(cx, canopyCenterY + h * 0.02), width: cabW, height: cabH),
            const Radius.circular(3),
          ),
          p2,
        );
        final roof = Path()
          ..moveTo(cx, canopyCenterY - cabH * 0.9)
          ..lineTo(cx - cabW * 0.65, canopyCenterY - cabH * 0.25)
          ..lineTo(cx + cabW * 0.65, canopyCenterY - cabH * 0.25)
          ..close();
        canvas.drawPath(roof, Paint()..color = trunk);
        canvas.drawCircle(Offset(cx, canopyCenterY + h * 0.02), w * 0.032 * growthScale, Paint()..color = const Color(0xFFFEF08A));
        break;

      case 'celestial':
        canvas.drawCircle(Offset(cx, canopyCenterY), w * 0.32 * growthScale, Paint()..color = secondary.withOpacity(0.18));
        final r = w * 0.21 * growthScale;
        canvas.drawCircle(Offset(cx - r * 0.65, canopyCenterY + r * 0.15), r * 0.85, p1);
        canvas.drawCircle(Offset(cx + r * 0.65, canopyCenterY + r * 0.15), r * 0.85, p1);
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.28), r * 0.98, p1);
        // Twinkling stars & crescent
        final starP = Paint()..color = secondary;
        canvas.drawCircle(Offset(cx - w * 0.14 * growthScale, canopyCenterY - h * 0.06), w * 0.026, starP);
        canvas.drawCircle(Offset(cx + w * 0.14 * growthScale, canopyCenterY + h * 0.02), w * 0.022, starP);
        canvas.drawCircle(Offset(cx, canopyCenterY - h * 0.16 * growthScale), w * 0.042, starP);
        break;

      case 'wisteria':
        final r = w * 0.21 * growthScale;
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.15), r * 0.95, p1);
        for (var i = -2; i <= 2; i++) {
          final dx = cx + i * w * 0.08 * growthScale;
          for (var j = 0; j < 4; j++) {
            canvas.drawCircle(
              Offset(dx, canopyCenterY + j * h * 0.075 * growthScale),
              w * (0.048 - j * 0.006) * growthScale,
              j.isEven ? p2 : p1,
            );
          }
        }
        break;

      case 'baobab':
        final wideW = w * 0.20 * growthScale;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(cx - wideW * 0.5, baseY - trunkH * 1.15, wideW, trunkH * 1.15), Radius.circular(wideW * 0.3)),
          Paint()..color = trunk,
        );
        canvas.drawOval(
          Rect.fromCenter(center: Offset(cx, baseY - trunkH * 1.25), width: w * 0.64 * growthScale, height: h * 0.22 * growthScale),
          p1,
        );
        canvas.drawOval(
          Rect.fromCenter(center: Offset(cx, baseY - trunkH * 1.32), width: w * 0.44 * growthScale, height: h * 0.14 * growthScale),
          p2,
        );
        break;

      case 'clover':
        final ly = baseY - h * 0.34 * growthScale;
        canvas.drawLine(
          Offset(cx, baseY),
          Offset(cx, ly),
          Paint()..color = trunk..strokeWidth = w * 0.045 * growthScale..strokeCap = StrokeCap.round,
        );
        final r = w * 0.13 * growthScale;
        for (final off in const [(-1, -1), (1, -1), (-1, 1), (1, 1)]) {
          canvas.drawCircle(Offset(cx + off.$1 * r * 0.72, ly + off.$2 * r * 0.72), r, p1);
        }
        canvas.drawCircle(Offset(cx, ly), r * 0.35, p2);
        break;

      case 'dandelion':
        final py = baseY - trunkH - h * 0.06 * growthScale;
        canvas.drawCircle(Offset(cx, py), w * 0.22 * growthScale, Paint()..color = primary.withOpacity(0.88));
        canvas.drawCircle(Offset(cx, py), w * 0.08 * growthScale, p2);
        // Floating seeds
        canvas.drawCircle(Offset(cx + w * 0.26, py - h * 0.10), w * 0.028, p1);
        canvas.drawCircle(Offset(cx + w * 0.32, py - h * 0.02), w * 0.022, p2);
        break;

      case 'lantern':
        final r = w * 0.20 * growthScale;
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.15), r * 0.95, p1);
        for (final dx in const [-0.18, 0.0, 0.18]) {
          final lx = cx + w * dx * growthScale;
          canvas.drawOval(
            Rect.fromCenter(center: Offset(lx, canopyCenterY + h * 0.12 * growthScale), width: w * 0.10 * growthScale, height: h * 0.13 * growthScale),
            p2,
          );
        }
        break;

      case 'spooky':
        final bp = Paint()
          ..color = trunk
          ..strokeWidth = w * 0.055 * growthScale
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(Offset(cx, baseY - trunkH * 0.6), Offset(cx - w * 0.24 * growthScale, canopyCenterY - h * 0.12), bp);
        canvas.drawLine(Offset(cx, baseY - trunkH * 0.6), Offset(cx + w * 0.24 * growthScale, canopyCenterY - h * 0.10), bp);
        canvas.drawCircle(Offset(cx, canopyCenterY), w * 0.20 * growthScale, Paint()..color = primary.withOpacity(0.35));
        canvas.drawCircle(Offset(cx - w * 0.05, baseY - trunkH * 0.55), w * 0.024, p2);
        canvas.drawCircle(Offset(cx + w * 0.05, baseY - trunkH * 0.55), w * 0.024, p2);
        break;

      case 'fruit':
        final r = w * 0.21 * growthScale;
        canvas.drawCircle(Offset(cx - r * 0.72, canopyCenterY + r * 0.16), r * 0.85, p1);
        canvas.drawCircle(Offset(cx + r * 0.72, canopyCenterY + r * 0.16), r * 0.85, p1);
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.28), r * 1.0, p1);
        // Bright fruits dotted across canopy
        for (final pt in const [(-0.14, 0.02), (0.12, -0.02), (0.0, 0.08), (-0.06, -0.10), (0.15, 0.08)]) {
          canvas.drawCircle(
            Offset(cx + w * pt.$1 * growthScale, canopyCenterY + h * pt.$2 * growthScale),
            w * 0.042 * growthScale,
            p2,
          );
        }
        break;

      case 'flytrap':
        final stemP = Paint()
          ..color = trunk
          ..strokeWidth = w * 0.045 * growthScale
          ..strokeCap = StrokeCap.round;
        for (final side in const [-1.0, 1.0]) {
          final hx = cx + side * w * 0.18 * growthScale;
          final hy = baseY - h * 0.42 * growthScale;
          canvas.drawLine(Offset(cx, baseY), Offset(hx, hy), stemP);
          canvas.drawOval(Rect.fromCenter(center: Offset(hx, hy), width: w * 0.22 * growthScale, height: h * 0.16 * growthScale), p1);
          canvas.drawOval(Rect.fromCenter(center: Offset(hx, hy), width: w * 0.14 * growthScale, height: h * 0.09 * growthScale), p2);
        }
        break;

      default: // round, maple, bonsai
        final r = w * 0.20 * growthScale;
        canvas.drawCircle(Offset(cx - r * 0.72, canopyCenterY + r * 0.18), r * 0.86, p1);
        canvas.drawCircle(Offset(cx + r * 0.72, canopyCenterY + r * 0.18), r * 0.86, p1);
        canvas.drawCircle(Offset(cx, canopyCenterY - r * 0.28), r * 1.0, p2);
        canvas.drawCircle(Offset(cx + r * 0.18, canopyCenterY + r * 0.06), r * 0.72, Paint()..color = primary.withOpacity(0.75));
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _TreePainter oldDelegate) =>
      oldDelegate.species.id != species.id ||
      oldDelegate.progress != progress ||
      oldDelegate.withered != withered ||
      oldDelegate.showSoil != showSoil;
}

/// Interactive Forest Garden & Tree Species Shop Dialog
Future<void> showForestGardenDialog(
  BuildContext context, {
  required List<FocusLog> focusLogs,
}) async {
  await ForestStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _ForestGardenDialog(focusLogs: focusLogs),
  );
}

class _ForestGardenDialog extends StatefulWidget {
  final List<FocusLog> focusLogs;
  const _ForestGardenDialog({required this.focusLogs});

  @override
  State<_ForestGardenDialog> createState() => _ForestGardenDialogState();
}

class _ForestGardenDialogState extends State<_ForestGardenDialog> {
  int _tab = 0; // 0 = My Forest Garden, 1 = Tree Skins Shop, 2 = Biomes
  ForestPeriod _period = ForestPeriod.week;
  DateTime _anchor = DateTime.now();
  ForestHealthFilter _healthFilter = ForestHealthFilter.all;
  PlantedTree? _selectedTree;
  String _shopCategory = 'all';
  String _shopQuery = '';

  void _onForestChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    ForestStore.instance.addListener(_onForestChanged);
  }

  @override
  void dispose() {
    ForestStore.instance.removeListener(_onForestChanged);
    super.dispose();
  }

  List<PlantedTree> _periodTrees() {
    final all = ForestStore.instance.combinedForest(widget.focusLogs);
    return ForestStore.filterTrees(
      all,
      period: _period,
      anchor: _anchor,
      health: ForestHealthFilter.all,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final store = ForestStore.instance;
    final periodTrees = _periodTrees();
    final trees = ForestStore.filterTrees(
      periodTrees,
      period: ForestPeriod.all,
      anchor: _anchor,
      health: _healthFilter,
    );
    final healthy = periodTrees.where((t) => !t.withered).length;
    final withered = periodTrees.where((t) => t.withered).length;
    final totalMins = periodTrees.where((t) => !t.withered).fold<int>(0, (a, t) => a + t.minutes);

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.park_rounded, color: TempoColors.emerald500, size: 22),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('My Focus Forest', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: TempoColors.amber500.withOpacity(0.16),
              borderRadius: BorderRadius.circular(99),
              border: Border.all(color: TempoColors.amber500.withOpacity(0.45)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.monetization_on, size: 15, color: TempoColors.amber500),
                const SizedBox(width: 4),
                Text('${store.coins}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: TempoColors.amber500)),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 680,
        height: 490,
        child: Column(
          children: [
            // Tabs
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  avatar: const Icon(Icons.forest_outlined, size: 15),
                  label: Text('Garden ($healthy trees)', style: const TextStyle(fontSize: 12)),
                  selected: _tab == 0,
                  onSelected: (_) => setState(() => _tab = 0),
                ),
                ChoiceChip(
                  avatar: const Icon(Icons.storefront_outlined, size: 15),
                  label: Text('Tree Skins (${store.unlockedIds.length}/${ForestStore.catalog.length})', style: const TextStyle(fontSize: 12)),
                  selected: _tab == 1,
                  onSelected: (_) => setState(() => _tab = 1),
                ),
                ChoiceChip(
                  avatar: const Icon(Icons.landscape_outlined, size: 15),
                  label: Text('Biomes (${store.unlockedBiomeIds.length}/${ForestStore.biomes.length})', style: const TextStyle(fontSize: 12)),
                  selected: _tab == 2,
                  onSelected: (_) => setState(() => _tab = 2),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: _tab == 0
                  ? _buildGardenTab(isDark, trees, healthy, withered, totalMins)
                  : (_tab == 1 ? _buildShopTab(isDark) : _buildBiomesTab(isDark)),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }

  Widget _buildGardenTab(bool isDark, List<PlantedTree> trees, int healthy, int withered, int totalMins) {
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final isCurrent = ForestStore.isCurrentPeriod(_period, _anchor);
    final label = ForestStore.periodLabel(_period, _anchor);
    final periodTotal = healthy + withered;
    return Column(
      children: [
        // Row 1: Day / Week / Month / Year / All calendar period tabs
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final p in const [
                (ForestPeriod.day, 'Day'),
                (ForestPeriod.week, 'Week'),
                (ForestPeriod.month, 'Month'),
                (ForestPeriod.year, 'Year'),
                (ForestPeriod.all, 'All Time'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    label: Text(p.$2, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                    selected: _period == p.$1,
                    onSelected: (_) => setState(() {
                      _period = p.$1;
                      _selectedTree = null;
                    }),
                  ),
                ),
            ],
          ),
        ),
        if (_period != ForestPeriod.all) ...[
          const SizedBox(height: 6),
          // Row 2: < Date Period Stepper > + Today jump
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: isDark ? TempoColors.darkCard : TempoColors.slate50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: border),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Previous period',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.chevron_left_rounded, size: 20),
                  onPressed: () => setState(() {
                    _anchor = ForestStore.stepAnchor(_period, _anchor, -1);
                    _selectedTree = null;
                  }),
                ),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (!isCurrent) ...[
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => setState(() {
                            _anchor = DateTime.now();
                            _selectedTree = null;
                          }),
                          borderRadius: BorderRadius.circular(99),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: TempoColors.emerald500.withOpacity(0.16),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: const Text(
                              'Today',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: TempoColors.emerald500),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Next period',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.chevron_right_rounded, size: 20),
                  onPressed: isCurrent
                      ? null
                      : () => setState(() {
                            _anchor = ForestStore.stepAnchor(_period, _anchor, 1);
                            _selectedTree = null;
                          }),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 6),
        // Row 3: Healthy / Withered filter toggle + hours summary
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ChoiceChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              label: Text('All ($periodTotal)', style: const TextStyle(fontSize: 10.5)),
              selected: _healthFilter == ForestHealthFilter.all,
              onSelected: (_) => setState(() {
                _healthFilter = ForestHealthFilter.all;
                _selectedTree = null;
              }),
            ),
            ChoiceChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              label: Text('🌲 Grown ($healthy)', style: const TextStyle(fontSize: 10.5)),
              selected: _healthFilter == ForestHealthFilter.healthy,
              onSelected: (_) => setState(() {
                _healthFilter = ForestHealthFilter.healthy;
                _selectedTree = null;
              }),
            ),
            ChoiceChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              label: Text('🥀 Withered ($withered)', style: const TextStyle(fontSize: 10.5)),
              selected: _healthFilter == ForestHealthFilter.withered,
              onSelected: (_) => setState(() {
                _healthFilter = ForestHealthFilter.withered;
                _selectedTree = null;
              }),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(
                '${(totalMins / 60).toStringAsFixed(1)}h focused',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: isDark ? TempoColors.slate300 : TempoColors.slate600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // Forest Island Canvas
        Expanded(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: isDark
                    ? [ForestStore.instance.activeBiome.darkTop.withOpacity(0.70), ForestStore.instance.activeBiome.darkBottom]
                    : [ForestStore.instance.activeBiome.lightTop, ForestStore.instance.activeBiome.lightBottom],
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: ForestStore.instance.activeBiome.accent.withOpacity(0.45)),
            ),
            child: trees.isEmpty
                ? Center(
                    child: Text(
                      _healthFilter == ForestHealthFilter.withered
                          ? 'No withered trees in $label — great focus discipline!'
                          : _healthFilter == ForestHealthFilter.healthy
                              ? 'No grown trees in $label yet.\nFinish a Focus Timer session to plant one!'
                              : 'No trees planted in $label yet.\nFinish a Focus Timer session or log a manual focus slot to grow your forest!',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  )
                : GridView.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 86,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 0.9,
                    ),
                    itemCount: trees.length,
                    itemBuilder: (_, i) {
                      final t = trees[i];
                      final sp = ForestStore.instance.speciesById(t.speciesId);
                      final isSelected = _selectedTree?.id == t.id;
                      // Tree maturity visually scales with session length (15m = young, 60m+ = full giant!)
                      final maturity = (0.35 + (t.minutes / 60.0) * 0.65).clamp(0.35, 1.0);
                      return InkWell(
                        onTap: () => setState(() => _selectedTree = t),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          decoration: BoxDecoration(
                            color: isSelected
                                ? TempoColors.emerald500.withOpacity(0.22)
                                : Colors.white.withOpacity(isDark ? 0.05 : 0.45),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isSelected ? TempoColors.emerald500 : Colors.transparent,
                              width: 1.5,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              TreeIllustration(
                                species: sp,
                                progress: maturity,
                                withered: t.withered,
                                size: 54,
                              ),
                              Text(
                                t.minutes >= 60 && !t.withered ? '⭐ ${t.minutes}m' : '${t.minutes}m',
                                style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
        if (_selectedTree != null) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: isDark ? TempoColors.darkCard : Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: border),
            ),
            child: Row(
              children: [
                TreeIllustration(
                  species: ForestStore.instance.speciesById(_selectedTree!.speciesId),
                  withered: _selectedTree!.withered,
                  size: 40,
                  showSoil: false,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _selectedTree!.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        '${ForestStore.instance.speciesById(_selectedTree!.speciesId).name} · ${_selectedTree!.minutes}m · ${formatYmd(_selectedTree!.plantedAt)}${_selectedTree!.withered ? ' · Withered' : ' · +${_selectedTree!.coinsEarned} coins'}',
                        style: const TextStyle(fontSize: 11, color: TempoColors.slate500),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }


  Widget _buildBiomesTab(bool isDark) {
    final store = ForestStore.instance;
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final surface = isDark ? TempoColors.darkCard : Colors.white;
    return ListView.separated(
      itemCount: ForestStore.biomes.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final b = ForestStore.biomes[i];
        final unlocked = store.isBiomeUnlocked(b.id);
        final active = store.activeBiomeId == b.id;
        final canAfford = store.coins >= b.costCoins;
        return Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: active ? b.accent : border, width: active ? 2 : 1),
          ),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 46,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: isDark ? [b.darkTop, b.darkBottom] : [b.lightTop, b.lightBottom],
                  ),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: b.accent.withOpacity(0.5)),
                ),
                child: Icon(Icons.landscape_rounded, color: b.accent, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(b.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                    Text(b.tagline, style: const TextStyle(fontSize: 11, color: TempoColors.slate500)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (active)
                const FilledButton(onPressed: null, child: Text('Active', style: TextStyle(fontSize: 11)))
              else if (unlocked)
                OutlinedButton(
                  onPressed: () => unawaited(store.selectBiome(b.id)),
                  child: const Text('Equip', style: TextStyle(fontSize: 11)),
                )
              else
                FilledButton.icon(
                  onPressed: canAfford ? () => unawaited(store.unlockBiome(b.id)) : null,
                  icon: const Icon(Icons.monetization_on, size: 13),
                  label: Text('${b.costCoins}', style: const TextStyle(fontSize: 11)),
                  style: FilledButton.styleFrom(backgroundColor: TempoColors.amber500, foregroundColor: Colors.white),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildShopTab(bool isDark) {
    final store = ForestStore.instance;
    final border = isDark ? TempoColors.slate800 : TempoColors.slate200;
    final surface = isDark ? TempoColors.darkCard : Colors.white;

    final q = _shopQuery.trim().toLowerCase();
    final filtered = ForestStore.catalog.where((sp) {
      if (_shopCategory != 'all' && sp.category != _shopCategory) return false;
      if (q.isNotEmpty &&
          !sp.name.toLowerCase().contains(q) &&
          !sp.tagline.toLowerCase().contains(q) &&
          !sp.category.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList();

    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                onChanged: (v) => setState(() => _shopQuery = v),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search, size: 16),
                  hintText: 'Search ${ForestStore.catalog.length} trees (sakura, cactus, moon, cake...)',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final cat in const [
                ('all', 'All'),
                ('classic', '🌲 Classic'),
                ('flowers', '🌸 Flowers'),
                ('exotic', '🌵 Exotic'),
                ('fantasy', '✨ Fantasy'),
                ('seasonal', '🎂 Seasonal'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    label: Text(cat.$2, style: const TextStyle(fontSize: 11)),
                    selected: _shopCategory == cat.$1,
                    onSelected: (_) => setState(() => _shopCategory = cat.$1),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: GridView.builder(
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 195,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 0.84,
      ),
      itemCount: filtered.length,
      itemBuilder: (_, i) {
        final sp = filtered[i];
        final unlocked = store.isUnlocked(sp.id);
        final active = store.activeSpeciesId == sp.id;
        final canAfford = store.coins >= sp.costCoins;

        return Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? TempoColors.emerald500 : border,
              width: active ? 2 : 1,
            ),
          ),
          child: Column(
            children: [
              Stack(
                alignment: Alignment.topRight,
                children: [
                  Center(child: TreeIllustration(species: sp, progress: 1.0, size: 78)),
                  IconButton(
                    tooltip: 'Preview 5 growth stages',
                    icon: const Icon(Icons.visibility_outlined, size: 15, color: TempoColors.slate500),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                    onPressed: () => unawaited(showSpeciesGrowthPreview(context, sp)),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(sp.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Expanded(
                child: Text(
                  sp.tagline,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10, color: TempoColors.slate500),
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: active
                    ? FilledButton(
                        onPressed: null,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          minimumSize: const Size(0, 30),
                        ),
                        child: const Text('Equipped', style: TextStyle(fontSize: 11)),
                      )
                    : unlocked
                        ? OutlinedButton(
                            onPressed: () => unawaited(store.selectSpecies(sp.id)),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              minimumSize: const Size(0, 30),
                            ),
                            child: const Text('Equip', style: TextStyle(fontSize: 11)),
                          )
                        : FilledButton.icon(
                            onPressed: canAfford
                                ? () async {
                                    final ok = await store.unlockSpecies(sp.id);
                                    if (ok && mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('Unlocked & equipped ${sp.name}!')),
                                      );
                                    }
                                  }
                                : null,
                            icon: const Icon(Icons.monetization_on, size: 13),
                            label: Text('${sp.costCoins}', style: const TextStyle(fontSize: 11)),
                            style: FilledButton.styleFrom(
                              backgroundColor: TempoColors.amber500,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              minimumSize: const Size(0, 30),
                            ),
                          ),
              ),
            ],
          ),
        );
      },
    ),
        ),
      ],
    );
  }
}

/// Generates a quick preview of growth stages (Seed -> Sapling -> Young -> Full)
Future<void> showSpeciesGrowthPreview(BuildContext context, TreeSpecies species) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('${species.name} Growth Stages', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
      content: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final st in const [('Seed', 0.12, false), ('Sapling', 0.40, false), ('Growing', 0.72, false), ('Full', 1.0, false), ('Withered', 1.0, true)])
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TreeIllustration(species: species, progress: math.min(1.0, st.$2), withered: st.$3, size: 58),
                Text(st.$1, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600)),
              ],
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
      ],
    ),
  );
}
