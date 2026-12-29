import 'package:flutter/widgets.dart';

import '../theme/enuma_tokens.dart';

/// Ultra-minimal top-right astronomical telemetry readout (`NODES · SYN · TICK(ms) · FPS`).
class TelemetryHud extends StatelessWidget {
  final int starCount;
  final int synapseCount;
  final double tickMs;
  final double fps;
  final bool expanded;
  final VoidCallback onToggle;

  const TelemetryHud({
    super.key,
    required this.starCount,
    required this.synapseCount,
    required this.tickMs,
    required this.fps,
    required this.expanded,
    required this.onToggle,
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
    final String msStr = tickMs.toStringAsFixed(2);
    final String fpsStr = fps.round().toString();

    final String label = expanded
        ? 'NODES $starsStr · SYNAPSES $synStr · QUERY ${msStr}ms · $fpsStr FPS'
        : '$starsStr · ${msStr}ms · $fpsStr FPS';

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onToggle,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
        decoration: BoxDecoration(
          color: expanded ? EnumaTokens.hudSurface : const Color(0x6605070A),
          border: Border.all(
            color: expanded ? EnumaTokens.hairline : const Color(0x1F94A3B8),
            width: 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: expanded ? EnumaTokens.textPrimary : EnumaTokens.textMuted,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 11.0,
            letterSpacing: 0.4,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
