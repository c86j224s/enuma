import 'dart:ui';

/// Space Opera × Ancient Astronomical Observatory HUD design tokens.
abstract final class EnumaTokens {
  /// Deep Space Black (`#05070A`).
  static const Color voidBlack = Color(0xFF05070A);

  /// HUD surface (`#0A0E14`, high legibility without heavy blur).
  static const Color hudSurface = Color(0xEB0A0E14);

  /// Elevated input/sheet surface (`#0D131C`).
  static const Color hudElevated = Color(0xF20D131C);

  /// 1px hairline border (`rgba(148, 163, 184, 0.22)`).
  static const Color hairline = Color(0x3894A3B8);

  /// Focused 1px hairline border (`rgba(203, 213, 225, 0.55)`).
  static const Color hairlineActive = Color(0x8CCBD5E1);

  /// Primary text (`#E2E8F0`).
  static const Color textPrimary = Color(0xFFE2E8F0);

  /// Secondary text (`#94A3B8`).
  static const Color textSecondary = Color(0xFF94A3B8);

  /// Muted telemetry text (`#94A3B8` at subtle opacity).
  static const Color textMuted = Color(0x8894A3B8);

  /// Stellar ignition / active synapse amber (`#F59E0B` / `#FDE68A`).
  static const Color starAmber = Color(0xFFF59E0B);
  static const Color starGold = Color(0xFFFDE68A);

  /// Bundled OFL font families (100% offline + Web CanvasKit safe).
  static const String monoFont = 'JetBrainsMono';
  static const String koreanFont = 'IBMPlexSansKR';
  static const List<String> monoFallback = <String>[
    'IBMPlexSansKR',
    'Apple SD Gothic Neo',
    'Malgun Gothic',
    'sans-serif',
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

  static Color constellationColor(int clusterId, {int alpha = 0xFF}) {
    final int rgb =
        constellationRgb[clusterId.abs() % constellationRgb.length];
    return Color(((alpha & 0xFF) << 24) | rgb);
  }

  static int packModulateColor(int clusterId, double energy) {
    final int rgb =
        constellationRgb[clusterId.abs() % constellationRgb.length];
    if (energy > 1.30) {
      // Newly ignited / selected star shifts toward warm stellar gold flare
      const int flareRgb = 0xFEF3C7;
      return (0xFF << 24) | flareRgb;
    }
    final double clamped = energy.clamp(0.12, 1.30);
    final double brightness = (clamped / 1.10).clamp(0.18, 1.0);

    final int r = (((rgb >> 16) & 0xFF) * brightness).round().clamp(0, 255);
    final int g = (((rgb >> 8) & 0xFF) * brightness).round().clamp(0, 255);
    final int b = ((rgb & 0xFF) * brightness).round().clamp(0, 255);
    final int a = (brightness * 255.0).round().clamp(28, 255);

    return (a << 24) | (r << 16) | (g << 8) | b;
  }
}
