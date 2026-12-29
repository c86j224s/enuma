import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../datasource/cosmos_models.dart';
import '../theme/enuma_tokens.dart';

/// Reusable row of crisp node color swatches (`성단 기본` + 8 vivid custom colors).
class NodeColorPaletteRow extends StatelessWidget {
  final int? selectedRgb;
  final ValueChanged<int?> onSelect;

  const NodeColorPaletteRow({
    super.key,
    required this.selectedRgb,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0;
              i < EnumaTokens.nodeColorPresets.length;
              i++) ...<Widget>[
            if (i > 0) const SizedBox(width: 8.0),
            _ColorSwatchDot(
              preset: EnumaTokens.nodeColorPresets[i],
              selected: selectedRgb == EnumaTokens.nodeColorPresets[i].rgb,
              onTap: () => onSelect(EnumaTokens.nodeColorPresets[i].rgb),
            ),
          ],
        ],
      ),
    );
  }
}

class _ColorSwatchDot extends StatelessWidget {
  final NodeColorPreset preset;
  final bool selected;
  final VoidCallback onTap;

  const _ColorSwatchDot({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final int? rgb = preset.rgb;
    final Color fill = rgb != null
        ? Color(0xFF000000 | rgb)
        : const Color(0xFF1E293B);

    return Tooltip(
      message: preset.name,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 22.0,
          height: 22.0,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected
                  ? const Color(0xFFFFFFFF)
                  : const Color(0x5594A3B8),
              width: selected ? 1.8 : 1.0,
            ),
          ),
          child: Container(
            width: 14.0,
            height: 14.0,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fill,
            ),
            child: rgb == null
                ? const Text(
                    'A',
                    style: TextStyle(
                      color: EnumaTokens.textPrimary,
                      fontFamily: EnumaTokens.monoFont,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

/// Auto-expanding Quick Capture HUD bar with per-node custom color picker.
class QuickCaptureBar extends StatefulWidget {
  final FocusNode focusNode;
  final bool isMobileLayout;
  final List<ConstellationItem> constellations;
  final Future<void> Function(String rawText, int? colorRgb) onIgnite;
  final VoidCallback onEscapeToNav;

  const QuickCaptureBar({
    super.key,
    required this.focusNode,
    required this.isMobileLayout,
    required this.constellations,
    required this.onIgnite,
    required this.onEscapeToNav,
  });

  @override
  State<QuickCaptureBar> createState() => _QuickCaptureBarState();
}

class _QuickCaptureBarState extends State<QuickCaptureBar> {
  final TextEditingController _controller = TextEditingController();
  bool _manualExpanded = false;
  bool _submitting = false;
  bool _hasFocus = false;
  bool _showColorPalette = false;
  int? _selectedColorRgb;

  bool get _isMultiLine =>
      _manualExpanded || _controller.text.contains('\n');

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
    widget.focusNode.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.isMobileLayout) {
        widget.focusNode.requestFocus();
      }
    });
  }

  void _onTextChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onFocusChanged() {
    if (mounted) {
      setState(() {
        _hasFocus = widget.focusNode.hasFocus;
      });
    }
  }

  Future<void> _submit() async {
    final String text = _controller.text.trim();
    if (text.isEmpty || _submitting) {
      return;
    }
    setState(() {
      _submitting = true;
    });
    try {
      await widget.onIgnite(text, _selectedColorRgb);
      if (!mounted) {
        return;
      }
      _controller.clear();
      setState(() {
        _manualExpanded = false;
        _showColorPalette = false;
      });
      if (!widget.isMobileLayout) {
        widget.focusNode.requestFocus();
      }
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
        });
      }
    }
  }

  void _insertSyntaxToken(String snippet, {int cursorOffsetFromEnd = 0}) {
    final TextSelection sel = _controller.selection;
    final String text = _controller.text;
    final int start = sel.isValid ? sel.start : text.length;
    final int end = sel.isValid ? sel.end : text.length;

    final String prefix =
        (start > 0 && text[start - 1] != ' ' && text[start - 1] != '\n')
            ? ' '
            : '';
    final String inserted = '$prefix$snippet';
    final String updated = text.replaceRange(start, end, inserted);
    final int nextCursor = start + inserted.length - cursorOffsetFromEnd;

    _controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: nextCursor),
    );
    widget.focusNode.requestFocus();
  }

  KeyEventResult _handleInputKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_showColorPalette) {
        setState(() {
          _showColorPalette = false;
        });
        return KeyEventResult.handled;
      }
      if (_manualExpanded && _controller.text.trim().isEmpty) {
        setState(() {
          _manualExpanded = false;
        });
      }
      widget.onEscapeToNav();
      return KeyEventResult.handled;
    }

    final bool isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) {
      return KeyEventResult.ignored;
    }

    final Set<LogicalKeyboardKey> pressed =
        HardwareKeyboard.instance.logicalKeysPressed;
    final bool hasMetaOrCtrl =
        pressed.contains(LogicalKeyboardKey.metaLeft) ||
            pressed.contains(LogicalKeyboardKey.metaRight) ||
            pressed.contains(LogicalKeyboardKey.controlLeft) ||
            pressed.contains(LogicalKeyboardKey.controlRight);
    final bool hasShift = pressed.contains(LogicalKeyboardKey.shiftLeft) ||
        pressed.contains(LogicalKeyboardKey.shiftRight);

    if (hasMetaOrCtrl) {
      _submit();
      return KeyEventResult.handled;
    }

    if (!_isMultiLine && !widget.isMobileLayout) {
      if (hasShift) {
        setState(() {
          _manualExpanded = true;
        });
        _insertNewlineAtCursor();
        return KeyEventResult.handled;
      }
      _submit();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _insertNewlineAtCursor() {
    final TextSelection sel = _controller.selection;
    final String text = _controller.text;
    final int start = sel.isValid ? sel.start : text.length;
    final int end = sel.isValid ? sel.end : text.length;
    final String updated = text.replaceRange(start, end, '\n');
    _controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + 1),
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    widget.focusNode.removeListener(_onFocusChanged);
    _controller.dispose();
    super.dispose();
  }

  Widget _buildQuickChips() {
    final List<ConstellationItem> topClusters =
        widget.constellations.take(3).toList(growable: false);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          _SyntaxChip(
            label: '[[성단]]',
            accent: true,
            onTap: () => _insertSyntaxToken('[[]]', cursorOffsetFromEnd: 2),
          ),
          const SizedBox(width: 6.0),
          _SyntaxChip(
            label: '#태그',
            accent: false,
            onTap: () => _insertSyntaxToken('#'),
          ),
          for (final ConstellationItem c in topClusters) ...<Widget>[
            const SizedBox(width: 6.0),
            _SyntaxChip(
              label: '[[${c.name}]]',
              accent: false,
              onTap: () => _insertSyntaxToken('[[${c.name}]]'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildColorTriggerButton() {
    final Color previewColor = _selectedColorRgb != null
        ? Color(0xFF000000 | _selectedColorRgb!)
        : const Color(0xFF38BDF8);
    return Tooltip(
      message: '노드 구체·고리 색상 선택',
      child: GestureDetector(
        key: const ValueKey<String>('enuma-capture-color-trigger'),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          setState(() {
            _showColorPalette = !_showColorPalette;
          });
        },
        child: Container(
          width: 22.0,
          height: 22.0,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: _selectedColorRgb != null
                  ? previewColor
                  : const Color(0x8894A3B8),
              width: 1.2,
            ),
          ),
          child: Container(
            width: 10.0,
            height: 10.0,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: previewColor,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool multi = _isMultiLine;
    final bool hasText = _controller.text.trim().isNotEmpty;

    return GestureDetector(
      onVerticalDragEnd: widget.isMobileLayout
          ? (DragEndDetails details) {
              if ((details.primaryVelocity ?? 0.0) < -260.0 && hasText) {
                _submit();
              }
            }
          : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_showColorPalette)
            Container(
              margin: const EdgeInsets.only(bottom: 6.0),
              padding: const EdgeInsets.symmetric(
                horizontal: 10.0,
                vertical: 7.0,
              ),
              decoration: BoxDecoration(
                color: EnumaTokens.hudElevated,
                border: Border.all(color: EnumaTokens.hairlineActive, width: 1.0),
              ),
              child: NodeColorPaletteRow(
                selectedRgb: _selectedColorRgb,
                onSelect: (int? rgb) {
                  setState(() {
                    _selectedColorRgb = rgb;
                    _showColorPalette = false;
                  });
                  widget.focusNode.requestFocus();
                },
              ),
            ),
          if (widget.isMobileLayout && (_hasFocus || hasText)) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: 6.0),
              child: _buildQuickChips(),
            ),
          ],
          CustomPaint(
            foregroundPainter: _CornerReticlePainter(active: _hasFocus),
            child: Container(
              constraints: BoxConstraints(
                maxHeight: multi ? 300.0 : 56.0,
              ),
              decoration: BoxDecoration(
                color: EnumaTokens.hudSurface,
                border: Border.all(
                  color: _hasFocus
                      ? EnumaTokens.hairlineActive
                      : EnumaTokens.hairline,
                  width: 1.0,
                ),
              ),
              padding: const EdgeInsets.symmetric(
                horizontal: 10.0,
                vertical: 6.0,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: Row(
                      crossAxisAlignment: multi
                          ? CrossAxisAlignment.start
                          : CrossAxisAlignment.center,
                      children: <Widget>[
                        Padding(
                          padding: EdgeInsets.only(top: multi ? 3.0 : 0.0),
                          child: _buildColorTriggerButton(),
                        ),
                        const SizedBox(width: 8.0),
                        Expanded(
                          child: Focus(
                            onKeyEvent: _handleInputKey,
                            child: TextField(
                              key: const ValueKey<String>(
                                'enuma-quick-capture-input',
                              ),
                              controller: _controller,
                              focusNode: widget.focusNode,
                              autofocus: !widget.isMobileLayout,
                              minLines: multi ? 3 : 1,
                              maxLines: multi ? 10 : null,
                              keyboardType: TextInputType.multiline,
                              textInputAction: multi || widget.isMobileLayout
                                  ? TextInputAction.newline
                                  : TextInputAction.send,
                              onSubmitted: (_) {
                                if (!multi && !widget.isMobileLayout) {
                                  _submit();
                                }
                              },
                              style: const TextStyle(
                                color: EnumaTokens.textPrimary,
                                fontFamily: EnumaTokens.monoFont,
                                fontFamilyFallback: EnumaTokens.monoFallback,
                                fontSize: 13.0,
                                height: 1.45,
                              ),
                              cursorColor: EnumaTokens.starGold,
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(
                                  vertical: 4.0,
                                ),
                                hintText: multi
                                    ? '마크다운 문서를 작성하세요... (첫 줄 제목 · [[성단]] · #태그)'
                                    : '생각 점화... [[성단]] #태그 (좌측 원으로 색상 지정)',
                                hintStyle: const TextStyle(
                                  color: EnumaTokens.textMuted,
                                  fontFamily: EnumaTokens.monoFont,
                                  fontFamilyFallback: EnumaTokens.monoFallback,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6.0),
                        Tooltip(
                          message: multi ? '한 줄 모드로 축소' : '멀티라인 문서 모드로 확장',
                          child: InkWell(
                            onTap: () {
                              setState(() {
                                _manualExpanded = !multi;
                              });
                              widget.focusNode.requestFocus();
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(4.0),
                              child: Icon(
                                multi
                                    ? Icons.close_fullscreen
                                    : Icons.open_in_full,
                                size: 14.0,
                                color: EnumaTokens.textSecondary,
                              ),
                            ),
                          ),
                        ),
                        if (!multi) ...<Widget>[
                          const SizedBox(width: 4.0),
                          _IgniteButton(
                            key: const ValueKey<String>('enuma-ignite-button'),
                            enabled: hasText && !_submitting,
                            label: widget.isMobileLayout ? '↑' : '점화',
                            onTap: _submit,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (multi) ...<Widget>[
                    const SizedBox(height: 6.0),
                    Container(
                      padding: const EdgeInsets.only(top: 6.0),
                      decoration: const BoxDecoration(
                        border: Border(
                          top: BorderSide(
                            color: EnumaTokens.hairline,
                            width: 1.0,
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          if (!widget.isMobileLayout)
                            Expanded(child: _buildQuickChips())
                          else
                            const Text(
                              'DOCUMENT NODE',
                              style: TextStyle(
                                color: EnumaTokens.textMuted,
                                fontFamily: EnumaTokens.monoFont,
                                fontSize: 11.0,
                              ),
                            ),
                          const SizedBox(width: 8.0),
                          _IgniteButton(
                            key: const ValueKey<String>('enuma-ignite-button'),
                            enabled: hasText && !_submitting,
                            label: widget.isMobileLayout
                                ? '점화 ↑'
                                : '점화 ⌘+ENTER',
                            onTap: _submit,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SyntaxChip extends StatelessWidget {
  final String label;
  final bool accent;
  final VoidCallback onTap;

  const _SyntaxChip({
    required this.label,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7.0, vertical: 3.0),
        decoration: BoxDecoration(
          color: const Color(0xCC080C12),
          border: Border.all(
            color: accent ? const Color(0x66F59E0B) : EnumaTokens.hairline,
            width: 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: accent ? EnumaTokens.starGold : EnumaTokens.textSecondary,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 11.0,
          ),
        ),
      ),
    );
  }
}

class _IgniteButton extends StatelessWidget {
  final bool enabled;
  final String label;
  final VoidCallback onTap;

  const _IgniteButton({
    super.key,
    required this.enabled,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
        decoration: BoxDecoration(
          color: enabled ? const Color(0x26F59E0B) : const Color(0x00000000),
          border: Border.all(
            color: enabled ? const Color(0x88F59E0B) : EnumaTokens.hairline,
            width: 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: enabled ? EnumaTokens.starGold : EnumaTokens.textMuted,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 11.0,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _CornerReticlePainter extends CustomPainter {
  final bool active;

  const _CornerReticlePainter({required this.active});

  @override
  void paint(Canvas canvas, Size size) {
    final Paint p = Paint()
      ..color = active ? EnumaTokens.starGold : const Color(0x6694A3B8)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    const double len = 6.0;
    canvas.drawLine(Offset.zero, const Offset(len, 0), p);
    canvas.drawLine(Offset.zero, const Offset(0, len), p);
    canvas.drawLine(Offset(size.width - len, 0), Offset(size.width, 0), p);
    canvas.drawLine(Offset(size.width, 0), Offset(size.width, len), p);
    canvas.drawLine(Offset(0, size.height - len), Offset(0, size.height), p);
    canvas.drawLine(Offset(0, size.height), Offset(len, size.height), p);
    canvas.drawLine(
      Offset(size.width - len, size.height),
      Offset(size.width, size.height),
      p,
    );
    canvas.drawLine(
      Offset(size.width, size.height - len),
      Offset(size.width, size.height),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant _CornerReticlePainter oldDelegate) =>
      oldDelegate.active != active;
}
