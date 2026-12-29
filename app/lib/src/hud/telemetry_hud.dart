import 'package:flutter/widgets.dart';

import '../theme/enuma_tokens.dart';

/// Ultra-minimal top-right astronomical telemetry readout (`NODES · SYN · QUERY(ms) · FPS`).
/// Subtle by default (zero cockpit clutter); tap or press `F3` to expand details + `+10k` bench trigger.
class TelemetryHud extends StatelessWidget {
  final int starCount;
  final int synapseCount;
  final double queryMs;
  final double fps;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback? onSeed10k;

  const TelemetryHud({
    super.key,
    required this.starCount,
    required this.synapseCount,
    required this.queryMs,
    required this.fps,
    required this.expanded,
    required this.onToggle,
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
        if (expanded && onSeed10k != null && starCount < 10000) ...<Widget>[
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSeed10k,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 7.0,
                vertical: 4.0,
              ),
              decoration: BoxDecoration(
                color: EnumaTokens.hudSurface,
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
            padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
            decoration: BoxDecoration(
              color:
                  expanded ? EnumaTokens.hudSurface : const Color(0x5505070A),
              border: Border.all(
                color:
                    expanded ? EnumaTokens.hairline : const Color(0x1894A3B8),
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
