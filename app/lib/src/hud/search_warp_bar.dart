import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../datasource/cosmos_models.dart';
import '../theme/enuma_tokens.dart';

/// `/` Instant Real-Time FTS5 Search Warp Bar with rounded capsule borders.
class SearchWarpBar extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<SearchHitItem> hits;
  final int selectedIndex;
  final double queryMs;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<int> onMoveSelection;
  final VoidCallback onConfirmSelection;
  final ValueChanged<SearchHitItem> onTapHit;
  final VoidCallback onClose;

  const SearchWarpBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hits,
    required this.selectedIndex,
    required this.queryMs,
    required this.onQueryChanged,
    required this.onMoveSelection,
    required this.onConfirmSelection,
    required this.onTapHit,
    required this.onClose,
  });

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      onClose();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.tab) {
      onMoveSelection(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      onMoveSelection(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      onConfirmSelection();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final bool hasQuery = controller.text.trim().isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          height: 50.0,
          padding: const EdgeInsets.symmetric(horizontal: 12.0),
          decoration: BoxDecoration(
            color: EnumaTokens.hudElevated,
            borderRadius: BorderRadius.circular(EnumaTokens.barRadius),
            border: Border.all(
              color: const Color(0x99F59E0B),
              width: 1.15,
            ),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x78000000),
                blurRadius: 22.0,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8.5,
                  vertical: 3.0,
                ),
                decoration: BoxDecoration(
                  color: const Color(0x28F59E0B),
                  borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                  border: Border.all(
                    color: const Color(0x88F59E0B),
                    width: 1.0,
                  ),
                ),
                child: const Text(
                  '/ WARP',
                  style: TextStyle(
                    color: EnumaTokens.starGold,
                    fontFamily: EnumaTokens.monoFont,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const SizedBox(width: 10.0),
              Expanded(
                child: Focus(
                  onKeyEvent: _handleKey,
                  child: TextField(
                    key: const ValueKey<String>('enuma-search-input'),
                    controller: controller,
                    focusNode: focusNode,
                    autofocus: true,
                    maxLines: 1,
                    onChanged: onQueryChanged,
                    onSubmitted: (_) => onConfirmSelection(),
                    style: const TextStyle(
                      color: EnumaTokens.textPrimary,
                      fontFamily: EnumaTokens.monoFont,
                      fontFamilyFallback: EnumaTokens.monoFallback,
                      fontSize: 13.0,
                    ),
                    cursorColor: EnumaTokens.starGold,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '별 · 문서 실시간 검색 (Enter 워프 · ↑↓ 이동 · Esc 닫기)',
                      hintStyle: TextStyle(
                        color: EnumaTokens.textMuted,
                        fontFamily: EnumaTokens.monoFont,
                        fontFamilyFallback: EnumaTokens.monoFallback,
                        fontSize: 12.0,
                      ),
                    ),
                  ),
                ),
              ),
              if (hasQuery) ...<Widget>[
                const SizedBox(width: 6.0),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8.0,
                    vertical: 3.0,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x66080D14),
                    borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                    border: Border.all(
                      color: EnumaTokens.hairline,
                      width: 1.0,
                    ),
                  ),
                  child: Text(
                    '${hits.length}건 · ${queryMs.toStringAsFixed(2)}ms',
                    style: const TextStyle(
                      color: EnumaTokens.textSecondary,
                      fontFamily: EnumaTokens.monoFont,
                      fontFamilyFallback: EnumaTokens.monoFallback,
                      fontSize: 10.5,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 6.0),
              InkWell(
                key: const ValueKey<String>('enuma-search-close'),
                borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                onTap: onClose,
                child: const Padding(
                  padding: EdgeInsets.all(6.0),
                  child: Icon(
                    Icons.close,
                    size: 16.0,
                    color: EnumaTokens.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (hits.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8.0),
          SizedBox(
            height: 32.0,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: hits.length > 8 ? 8 : hits.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6.0),
              itemBuilder: (BuildContext context, int index) {
                final SearchHitItem item = hits[index];
                final bool active = index == selectedIndex;
                return GestureDetector(
                  onTap: () => onTapHit(item),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11.0,
                      vertical: 6.0,
                    ),
                    decoration: BoxDecoration(
                      color: active
                          ? const Color(0x30F59E0B)
                          : EnumaTokens.hudSurface,
                      borderRadius:
                          BorderRadius.circular(EnumaTokens.pillRadius),
                      border: Border.all(
                        color: active
                            ? const Color(0xAAF59E0B)
                            : EnumaTokens.hairline,
                        width: 1.0,
                      ),
                    ),
                    child: Text(
                      '◈ ${item.constellationName} · ${item.title}',
                      style: TextStyle(
                        color: active
                            ? EnumaTokens.starGold
                            : EnumaTokens.textPrimary,
                        fontFamily: EnumaTokens.monoFont,
                        fontFamilyFallback: EnumaTokens.monoFallback,
                        fontSize: 11.5,
                        fontWeight:
                            active ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}
