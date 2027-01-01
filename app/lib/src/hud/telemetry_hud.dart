import 'package:flutter/widgets.dart';

import '../theme/enuma_tokens.dart';

/// Soft-rounded top-right astronomical telemetry pill + `/` Search Warp trigger pill.
class TelemetryHud extends StatelessWidget {
  final int starCount;
  final int synapseCount;
  final double queryMs;
  final double fps;
  final bool expanded;
  final bool searchActive;
  final VoidCallback onToggle;
  final VoidCallback onOpenSearch;
  final VoidCallback? onSeed10k;

  const TelemetryHud({
    super.key,
    required this.starCount,
    required this.synapseCount,
    required this.queryMs,
    required this.fps,
    required this.expanded,
    required this.searchActive,
    required this.onToggle,
    required this.onOpenSearch,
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
    final String starsStr = _formatThousands(starCount);
    final String synStr = _formatThousands(synapseCount);
    final String msStr = queryMs.toStringAsFixed(2);
    final String fpsStr = fps.round().toString();

    final String label = expanded
        ? 'NODES $starsStr · SYNAPSES $synStr · QUERY ${msStr}ms · $fpsStr FPS'
        : '$starsStr · ${msStr}ms · $fpsStr FPS';

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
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
        const SizedBox(width: 6.0),
        if (expanded && onSeed10k != null && starCount < 10000) ...<Widget>[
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
                border: Border.all(color: EnumaTokens.hairline, width: 1.0),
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
              horizontal: 10.5,
              vertical: 5.0,
            ),
            decoration: BoxDecoration(
              color:
                  expanded ? EnumaTokens.hudSurface : const Color(0x78070B11),
              borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
              border: Border.all(
                color:
                    expanded ? EnumaTokens.hairline : const Color(0x2894A3B8),
                width: 1.0,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color:
                    expanded ? EnumaTokens.textPrimary : EnumaTokens.textMuted,
                fontFamily: EnumaTokens.monoFont,
                fontFamilyFallback: EnumaTokens.monoFallback,
                fontSize: 11.0,
                letterSpacing: 0.3,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
