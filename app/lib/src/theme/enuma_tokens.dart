import 'dart:ui';

class NodeColorPreset {
  final String name;
  final int? rgb; // null = Auto (by Constellation)

  const NodeColorPreset(this.name, this.rgb);
}

/// Space Opera × Ancient Astronomical Observatory HUD design tokens.
abstract final class EnumaTokens {
  /// Deep Space Black (`#05070A`).
  static const Color voidBlack = Color(0xFF05070A);

  /// HUD surface (`#0A0E14`).
  static const Color hudSurface = Color(0xEB0A0E14);

  /// Elevated input/sheet surface (`#0D131C`).
  static const Color hudElevated = Color(0xF20D131C);

  /// 1px hairline border (`rgba(148, 163, 184, 0.24)`).
  static const Color hairline = Color(0x3D94A3B8);

  /// Focused 1px hairline border (`rgba(203, 213, 225, 0.60)`).
  static const Color hairlineActive = Color(0x99CBD5E1);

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
  /// and packs premultiplied ARGB for `Canvas.drawRawAtlas` `BlendMode.modulate`.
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

    final double brightness = isFocused
        ? 1.0
        : (energy.clamp(0.75, 1.25) / 1.05).clamp(0.78, 1.0);

    int r = (((rgb >> 16) & 0xFF) * brightness).round().clamp(0, 255);
    int g = (((rgb >> 8) & 0xFF) * brightness).round().clamp(0, 255);
    int b = ((rgb & 0xFF) * brightness).round().clamp(0, 255);

    if (isFocused) {
      // Subtle highlight lift when selected so user's custom hue stays vivid and recognizable
      r = (r + ((255 - r) * 0.22)).round().clamp(0, 255);
      g = (g + ((255 - g) * 0.22)).round().clamp(0, 255);
      b = (b + ((255 - b) * 0.22)).round().clamp(0, 255);
    }

    final int a = isFocused ? 255 : (brightness * 250.0).round().clamp(195, 255);
    return (a << 24) | (r << 16) | (g << 8) | b;
  }
}
