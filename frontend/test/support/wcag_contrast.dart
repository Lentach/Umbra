import 'dart:math' as math;

import 'package:flutter/material.dart';

/// WCAG 2.x contrast helpers (sRGB), shared by the theme contrast gates.

double _lin(double channel) {
  final c = channel / 255.0;
  return c <= 0.04045
      ? c / 12.92
      : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

double _lum(Color c) =>
    0.2126 * _lin((c.r * 255).roundToDouble()) +
    0.7152 * _lin((c.g * 255).roundToDouble()) +
    0.0722 * _lin((c.b * 255).roundToDouble());

double wcagContrast(Color a, Color b) {
  final la = _lum(a);
  final lb = _lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Composite [fg] at [alpha] over opaque [bg] in sRGB (how the canvas paints).
Color compositeOver(Color fg, double alpha, Color bg) => Color.fromARGB(
  255,
  ((fg.r * 255) * alpha + (bg.r * 255) * (1 - alpha)).round(),
  ((fg.g * 255) * alpha + (bg.g * 255) * (1 - alpha)).round(),
  ((fg.b * 255) * alpha + (bg.b * 255) * (1 - alpha)).round(),
);
