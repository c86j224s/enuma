import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../theme/enuma_tokens.dart';

class TelemetrySnapshot {
  final int starCount;
  final int synapseCount;
  final double queryMs;
  final double fps;
  final double rotationRadians;

  const TelemetrySnapshot({
    this.starCount = 0,
    this.synapseCount = 0,
    this.queryMs = 0.0,
    this.fps = 120.0,
    this.rotationRadians = 0.0,
  });
}

/// Soft-rounded top-right action & telemetry pills (`+ 점화`, `/ 검색`, `↻ N°`, `FPS`).
class TelemetryHud extends StatelessWidget {
  final ValueListenable<TelemetrySnapshot> telemetry;
  final bool isCompactMobile;
  final bool expanded;
  final bool captureActive;
  final bool hasCaptureDraft;
  final bool searchActive;
  final VoidCallback onToggle;
  final VoidCallback onOpenCapture;
  final VoidCallback onOpenSearch;
  final VoidCallback onResetRotation;
  final VoidCallback? onSeed10k;

  const TelemetryHud({
    super.key,
    required this.telemetry,
    this.isCompactMobile = false,
    required this.expanded,
    required this.captureActive,
    required this.hasCaptureDraft,
    required this.searchActive,
    required this.onToggle,
    required this.onOpenCapture,
    required this.onOpenSearch,
    required this.onResetRotation,
    this.onSeed10k,
  });

  static String _formatThousands(int value) {
    final String raw = value.toString();
    final StringBuffer sb = StringBuffer();
    for (int i = 0; i < raw.length; i++) {
      if (i > 0 && (raw.length - i) % 3 == 0) {
        sb.write(',');
      }
      sb.write(raw[i]);
    }
    return sb.toString();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TelemetrySnapshot>(
      valueListenable: telemetry,
      builder: (BuildContext context, TelemetrySnapshot snap, Widget? _) {
        final String starsStr = _formatThousands(snap.starCount);
        final String synStr = _formatThousands(snap.synapseCount);
        final String msStr = snap.queryMs.toStringAsFixed(2);
        final String fpsStr = snap.fps.round().toString();
        final int rotDeg = (snap.rotationRadians * 180.0 / math.pi).round();

        final String label = expanded
            ? 'NODES $starsStr · SYNAPSES $synStr · QUERY ${msStr}ms · $fpsStr FPS'
            : (isCompactMobile
                ? '$starsStr · $fpsStr FPS'
                : '$starsStr · ${msStr}ms · $fpsStr FPS');

        final bool highlightCapture = captureActive || hasCaptureDraft;

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            GestureDetector(
              key: const ValueKey<String>('enuma-capture-trigger'),
              behavior: HitTestBehavior.opaque,
              onTap: onOpenCapture,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10.5,
                  vertical: 5.0,
                ),
                decoration: BoxDecoration(
                  color: highlightCapture
                      ? const Color(0x2CF59E0B)
                      : const Color(0x990B1018),
                  borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                  border: Border.all(
                    color: highlightCapture
                        ? const Color(0x99F59E0B)
                        : EnumaTokens.hairline,
                    width: 1.0,
                  ),
                ),
                child: Text(
                  hasCaptureDraft ? '+ 점화 · 초안' : '+ 점화',
                  style: TextStyle(
                    color: highlightCapture
                        ? EnumaTokens.starGold
                        : EnumaTokens.textPrimary,
                    fontFamily: EnumaTokens.monoFont,
                    fontFamilyFallback: EnumaTokens.monoFallback,
                    fontSize: 11.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6.0),
            GestureDetector(
              key: const ValueKey<String>('enuma-search-trigger'),
              behavior: HitTestBehavior.opaque,
              onTap: onOpenSearch,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10.0,
                  vertical: 5.0,
                ),
                decoration: BoxDecoration(
                  color: searchActive
                      ? const Color(0x2CF59E0B)
                      : const Color(0x880B1018),
                  borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                  border: Border.all(
                    color: searchActive
                        ? const Color(0x99F59E0B)
                        : EnumaTokens.hairline,
                    width: 1.0,
                  ),
                ),
                child: Text(
                  '/ 검색',
                  style: TextStyle(
                    color: searchActive
                        ? EnumaTokens.starGold
                        : EnumaTokens.textSecondary,
                    fontFamily: EnumaTokens.monoFont,
                    fontFamilyFallback: EnumaTokens.monoFallback,
                    fontSize: 11.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (rotDeg.abs() >= 1) ...<Widget>[
              const SizedBox(width: 6.0),
              GestureDetector(
                key: const ValueKey<String>('enuma-reset-rotation'),
                behavior: HitTestBehavior.opaque,
                onTap: onResetRotation,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9.5,
                    vertical: 5.0,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x880B1018),
                    borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                    border: Border.all(
                      color: EnumaTokens.hairline,
                      width: 1.0,
                    ),
                  ),
                  child: Text(
                    '↻ $rotDeg°',
                    style: const TextStyle(
                      color: EnumaTokens.starGold,
                      fontFamily: EnumaTokens.monoFont,
                      fontSize: 11.0,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(width: 6.0),
            if (expanded &&
                onSeed10k != null &&
                snap.starCount < 10000) ...<Widget>[
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onSeed10k,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10.0,
                    vertical: 5.0,
                  ),
                  decoration: BoxDecoration(
                    color: EnumaTokens.hudSurface,
                    borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                    border: Border.all(
                      color: EnumaTokens.hairline,
                      width: 1.0,
                    ),
                  ),
                  child: const Text(
                    '+10k BENCH',
                    style: TextStyle(
                      color: EnumaTokens.starGold,
                      fontFamily: EnumaTokens.monoFont,
                      fontFamilyFallback: EnumaTokens.monoFallback,
                      fontSize: 10.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6.0),
            ],
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggle,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10.0,
                  vertical: 5.0,
                ),
                decoration: BoxDecoration(
                  color: expanded
                      ? EnumaTokens.hudSurface
                      : const Color(0x78070B11),
                  borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                  border: Border.all(
                    color: expanded
                        ? EnumaTokens.hairline
                        : const Color(0x2894A3B8),
                    width: 1.0,
                  ),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    color: expanded
                        ? EnumaTokens.textPrimary
                        : EnumaTokens.textMuted,
                    fontFamily: EnumaTokens.monoFont,
                    fontFamilyFallback: EnumaTokens.monoFallback,
                    fontSize: 11.0,
                    letterSpacing: 0.3,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
