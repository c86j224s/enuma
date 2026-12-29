import 'dart:ui';

/// Space Opera × Ancient Astronomical Observatory HUD design tokens.
abstract final class EnumaTokens {
  /// Deep Space Black (`#05070A`).
  static const Color voidBlack = Color(0xFF05070A);

  /// HUD surface (`#0A0E14`, low-alpha, no heavy blur to preserve 120fps).
  static const Color hudSurface = Color(0xCC0A0E14);

  /// 1px hairline border (`rgba(148, 163, 184, 0.22)`).
  static const Color hairline = Color(0x3894A3B8);

  /// Primary text (`#E2E8F0`).
  static const Color textPrimary = Color(0xFFE2E8F0);

  /// Muted telemetry text (`#94A3B8` at subtle opacity).
  static const Color textMuted = Color(0x9994A3B8);

  /// Monospace font family + fallbacks across macOS, Windows, iOS, Android, Web.
  static const String monoFont = 'JetBrains Mono';
  static const List<String> monoFallback = <String>[
    'SF Mono',
    'Menlo',
    'Consolas',
    'Roboto Mono',
    'monospace',
  ];

  /// Low-saturation O-B-A-F-G-K stellar spectral palette (no neon cyberpunk).
  static const List<int> constellationRgb = <int>[
    0x93C5FD, // Class O/B Ice Blue
    0xE2E8F0, // Class A Sirius White
    0xFDE68A, // Class F Pale Gold
    0xFCD34D, // Class G Solar Amber
    0xFDBA74, // Class K Warm Arcturus
    0xC4B5FD, // Faint Nebula Violet
  ];

  static int packModulateColor(int clusterId, double energy) {
    final int rgb =
        constellationRgb[clusterId.abs() % constellationRgb.length];
    final double clamped = energy.clamp(0.12, 1.35);
    final double brightness = (clamped / 1.15).clamp(0.15, 1.0);

    final int r = (((rgb >> 16) & 0xFF) * brightness).round().clamp(0, 255);
    final int g = (((rgb >> 8) & 0xFF) * brightness).round().clamp(0, 255);
    final int b = ((rgb & 0xFF) * brightness).round().clamp(0, 255);
    final int a = (brightness * 255.0).round().clamp(24, 255);

    return (a << 24) | (r << 16) | (g << 8) | b;
  }
}
