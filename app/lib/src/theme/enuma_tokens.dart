import 'dart:ui';

class NodeColorPreset {
  final String name;
  final int? rgb; // null = Auto (by Constellation)

  const NodeColorPreset(this.name, this.rgb);
}

/// Space Opera × Soft Rounded Astronomical Observatory HUD design tokens.
abstract final class EnumaTokens {
  /// Deep Space Black (`#05070A`).
  static const Color voidBlack = Color(0xFF05070A);

  /// HUD capsule/bar surface (`#0C1119` translucent).
  static const Color hudSurface = Color(0xEB0C1119);

  /// Elevated input/sheet surface (`#0F1622`).
  static const Color hudElevated = Color(0xF40F1622);

  /// Soft 1px border (`rgba(148, 163, 184, 0.24)`).
  static const Color hairline = Color(0x3D94A3B8);

  /// Focused soft border (`rgba(203, 213, 225, 0.58)`).
  static const Color hairlineActive = Color(0x94CBD5E1);

  /// Primary text (`#E2E8F0`).
  static const Color textPrimary = Color(0xFFE2E8F0);

  /// Secondary text (`#94A3B8`).
  static const Color textSecondary = Color(0xFF94A3B8);

  /// Muted telemetry text (`#94A3B8` at subtle opacity).
  static const Color textMuted = Color(0x8894A3B8);

  /// Danger / delete accent (`#FB7185`).
  static const Color dangerRose = Color(0xFFFB7185);

  /// Stellar ignition / active synapse amber (`#F59E0B` / `#FDE68A`).
  static const Color starAmber = Color(0xFFF59E0B);
  static const Color starGold = Color(0xFFFDE68A);

  /// Rounded radii tokens (soft capsule & card geometry).
  static const double pillRadius = 999.0;
  static const double barRadius = 24.0;
  static const double barExpandedRadius = 18.0;
  static const double sheetRadius = 22.0;
  static const double cardRadius = 14.0;

  /// Bundled OFL font families (100% offline + Web CanvasKit safe).
  static const String monoFont = 'JetBrainsMono';
  static const String koreanFont = 'IBMPlexSansKR';
  static const List<String> monoFallback = <String>[
    'IBMPlexSansKR',
    'Apple SD Gothic Neo',
    'Malgun Gothic',
    'sans-serif',
  ];

  /// Selectable custom colors for individual sphere+ring nodes.
  static const List<NodeColorPreset> nodeColorPresets = <NodeColorPreset>[
    NodeColorPreset('성단 기본', null),
    NodeColorPreset('아이스 블루', 0x38BDF8),
    NodeColorPreset('시리우스 화이트', 0xE2E8F0),
    NodeColorPreset('솔라 골드', 0xFBBF24),
    NodeColorPreset('오로라 민트', 0x34D399),
    NodeColorPreset('코랄 마스', 0xFB7185),
    NodeColorPreset('네뷸라 바이올렛', 0xA78BFA),
    NodeColorPreset('앰버 코퍼', 0xFB923C),
    NodeColorPreset('펄사 시안', 0x22D3EE),
  ];

  /// Default constellation palette when a node's custom color is `null`.
  static const List<int> constellationRgb = <int>[
    0x38BDF8, // Sky Ice Blue
    0xFBBF24, // Solar Gold
    0xA78BFA, // Nebula Violet
    0x34D399, // Aurora Mint
    0xFB7185, // Coral Mars
    0xE2E8F0, // Sirius White
  ];

  static Color constellationColor(int clusterId, {int alpha = 0xFF}) {
    final int rgb =
        constellationRgb[clusterId.abs() % constellationRgb.length];
    return Color(((alpha & 0xFF) << 24) | rgb);
  }

  static Color resolveNodeColor({int? customRgb, required int clusterId}) {
    final int rgb = customRgb ??
        constellationRgb[clusterId.abs() % constellationRgb.length];
    return Color(0xFF000000 | (rgb & 0x00FFFFFF));
  }

  /// Decodes `starBuffer[base + 3]` (`< 0` = custom 24-bit RGB, `>= 0` = constellation slot)
  /// and packs premultiplied ARGB for `Canvas.drawRawAtlas` `BlendMode.modulate`,
  /// respecting search dimming (`energy < 0.35`).
  static int packSphereModulateColor(
    double slotValue,
    double energy, {
    required bool isFocused,
  }) {
    final int rgb;
    if (slotValue < 0.0) {
      rgb = ((-slotValue).round() - 1) & 0x00FFFFFF;
    } else {
      final int clusterId = slotValue.toInt();
      rgb = constellationRgb[clusterId.abs() % constellationRgb.length];
    }

    final bool isDimmed = !isFocused && energy < 0.35;
    final double brightness = isFocused
        ? 1.0
        : (isDimmed
            ? energy.clamp(0.10, 0.30)
            : (energy.clamp(0.70, 1.35) / 1.05).clamp(0.72, 1.0));

    int r = (((rgb >> 16) & 0xFF) * brightness).round().clamp(0, 255);
    int g = (((rgb >> 8) & 0xFF) * brightness).round().clamp(0, 255);
    int b = ((rgb & 0xFF) * brightness).round().clamp(0, 255);

    if (isFocused || energy > 1.55) {
      r = (r + ((255 - r) * 0.22)).round().clamp(0, 255);
      g = (g + ((255 - g) * 0.22)).round().clamp(0, 255);
      b = (b + ((255 - b) * 0.22)).round().clamp(0, 255);
    }

    final int a = isFocused
        ? 255
        : (isDimmed
            ? (brightness * 230.0).round().clamp(28, 90)
            : (brightness * 250.0).round().clamp(190, 255));
    return (a << 24) | (r << 16) | (g << 8) | b;
  }
}
