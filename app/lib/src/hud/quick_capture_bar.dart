import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../datasource/draft_store.dart';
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
          width: 24.0,
          height: 24.0,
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
            width: 15.0,
            height: 15.0,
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

/// Centered, on-demand rounded Markdown Quick Capture bar with instant draft auto-save
/// so mobile backgrounding or closing the modal never loses work in progress.
class QuickCaptureBar extends StatefulWidget {
  final FocusNode focusNode;
  final bool isMobileLayout;
  final DraftStore draftStore;
  final VoidCallback onDraftStateChanged;
  final Future<void> Function(String rawMarkdown, int? colorRgb) onIgnite;
  final VoidCallback onClose;

  const QuickCaptureBar({
    super.key,
    required this.focusNode,
    required this.isMobileLayout,
    required this.draftStore,
    required this.onDraftStateChanged,
    required this.onIgnite,
    required this.onClose,
  });

  @override
  State<QuickCaptureBar> createState() => _QuickCaptureBarState();
}

class _QuickCaptureBarState extends State<QuickCaptureBar>
    with WidgetsBindingObserver {
  late final TextEditingController _controller;
  bool _manualExpanded = false;
  bool _submitting = false;
  bool _hasFocus = false;
  bool _showColorPalette = false;
  bool _restoredFromDraft = false;
  int? _selectedColorRgb;

  bool get _isMultiLine =>
      _manualExpanded || _controller.text.contains('\n');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final CaptureDraft? saved = widget.draftStore.loadCaptureDraft();
    if (saved != null && !saved.isEmpty) {
      _controller = TextEditingController(text: saved.body);
      _controller.selection =
          TextSelection.collapsed(offset: saved.body.length);
      _selectedColorRgb = saved.colorRgb;
      _manualExpanded = saved.multiLine || saved.body.contains('\n');
      _restoredFromDraft = true;
    } else {
      _controller = TextEditingController();
    }

    _controller.addListener(_onTextChanged);
    widget.focusNode.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.focusNode.requestFocus();
      }
    });
  }

  void _persistDraftNow() {
    if (_submitting) {
      return;
    }
    final String raw = _controller.text;
    if (raw.trim().isEmpty) {
      widget.draftStore.saveCaptureDraft(null);
    } else {
      widget.draftStore.saveCaptureDraft(
        CaptureDraft(
          body: raw,
          colorRgb: _selectedColorRgb,
          multiLine: _manualExpanded,
          updatedEpochMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    widget.onDraftStateChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _persistDraftNow();
    }
  }

  void _onTextChanged() {
    _persistDraftNow();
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

  void _discardDraft() {
    _controller.clear();
    widget.draftStore.saveCaptureDraft(null);
    widget.onDraftStateChanged();
    setState(() {
      _restoredFromDraft = false;
      _manualExpanded = false;
    });
    widget.focusNode.requestFocus();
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
      widget.draftStore.saveCaptureDraft(null);
      widget.onDraftStateChanged();
      if (!mounted) {
        return;
      }
      _controller.clear();
      setState(() {
        _manualExpanded = false;
        _showColorPalette = false;
        _restoredFromDraft = false;
      });
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
        });
      }
    }
  }

  void _insertMarkdownSnippet(
    String snippet, {
    int cursorOffsetFromEnd = 0,
    bool atLineStart = false,
  }) {
    final TextSelection sel = _controller.selection;
    final String text = _controller.text;
    final int start = sel.isValid ? sel.start : text.length;
    final int end = sel.isValid ? sel.end : text.length;

    String prefix = '';
    if (atLineStart) {
      if (start > 0 && text[start - 1] != '\n') {
        prefix = '\n';
      }
    } else if (start > 0 && text[start - 1] != ' ' && text[start - 1] != '\n') {
      prefix = ' ';
    }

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
      _persistDraftNow();
      widget.onClose();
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
    _persistDraftNow();
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onTextChanged);
    widget.focusNode.removeListener(_onFocusChanged);
    _controller.dispose();
    super.dispose();
  }

  Widget _buildMarkdownChips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          _MarkdownChip(
            label: '# 제목',
            accent: true,
            onTap: () => _insertMarkdownSnippet('# ', atLineStart: true),
          ),
          const SizedBox(width: 6.0),
          _MarkdownChip(
            label: '- 목록',
            accent: false,
            onTap: () => _insertMarkdownSnippet('- ', atLineStart: true),
          ),
          const SizedBox(width: 6.0),
          _MarkdownChip(
            label: '- [ ] 할 일',
            accent: false,
            onTap: () => _insertMarkdownSnippet('- [ ] ', atLineStart: true),
          ),
          const SizedBox(width: 6.0),
          _MarkdownChip(
            label: '**강조**',
            accent: false,
            onTap: () =>
                _insertMarkdownSnippet('****', cursorOffsetFromEnd: 2),
          ),
          const SizedBox(width: 6.0),
          _MarkdownChip(
            label: '`코드`',
            accent: false,
            onTap: () => _insertMarkdownSnippet('``', cursorOffsetFromEnd: 1),
          ),
          const SizedBox(width: 6.0),
          _MarkdownChip(
            label: '```블록```',
            accent: false,
            onTap: () {
              setState(() {
                _manualExpanded = true;
              });
              _insertMarkdownSnippet(
                '```\n\n```',
                cursorOffsetFromEnd: 4,
                atLineStart: true,
              );
            },
          ),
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
          width: 26.0,
          height: 26.0,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0x55080D14),
            border: Border.all(
              color: _selectedColorRgb != null
                  ? previewColor
                  : const Color(0x8894A3B8),
              width: 1.3,
            ),
          ),
          child: Container(
            width: 11.0,
            height: 11.0,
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
    final double barRadius =
        multi ? EnumaTokens.barExpandedRadius : EnumaTokens.barRadius;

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
          if (hasText)
            Padding(
              padding: const EdgeInsets.only(bottom: 7.0, left: 6.0, right: 6.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9.5,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xD80A0F18),
                      borderRadius:
                          BorderRadius.circular(EnumaTokens.pillRadius),
                      border: Border.all(
                        color: EnumaTokens.hairline,
                        width: 1.0,
                      ),
                    ),
                    child: Text(
                      _restoredFromDraft ? '초안 복원됨 · 자동 저장 중' : '초안 자동 저장됨 ✓',
                      style: const TextStyle(
                        color: EnumaTokens.textSecondary,
                        fontFamily: EnumaTokens.monoFont,
                        fontFamilyFallback: EnumaTokens.monoFallback,
                        fontSize: 10.5,
                      ),
                    ),
                  ),
                  GestureDetector(
                    key: const ValueKey<String>('enuma-capture-clear-draft'),
                    onTap: _discardDraft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9.5,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xD80A0F18),
                        borderRadius:
                            BorderRadius.circular(EnumaTokens.pillRadius),
                        border: Border.all(
                          color: EnumaTokens.hairline,
                          width: 1.0,
                        ),
                      ),
                      child: const Text(
                        '초안 비우기',
                        style: TextStyle(
                          color: EnumaTokens.textMuted,
                          fontFamily: EnumaTokens.monoFont,
                          fontFamilyFallback: EnumaTokens.monoFallback,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_showColorPalette)
            Container(
              margin: const EdgeInsets.only(bottom: 8.0),
              padding: const EdgeInsets.symmetric(
                horizontal: 14.0,
                vertical: 9.0,
              ),
              decoration: BoxDecoration(
                color: EnumaTokens.hudElevated,
                borderRadius: BorderRadius.circular(18.0),
                border: Border.all(
                  color: EnumaTokens.hairlineActive,
                  width: 1.0,
                ),
                boxShadow: const <BoxShadow>[
                  BoxShadow(
                    color: Color(0x78000000),
                    blurRadius: 18.0,
                    offset: Offset(0, 6),
                  ),
                ],
              ),
              child: NodeColorPaletteRow(
                selectedRgb: _selectedColorRgb,
                onSelect: (int? rgb) {
                  setState(() {
                    _selectedColorRgb = rgb;
                    _showColorPalette = false;
                  });
                  _persistDraftNow();
                  widget.focusNode.requestFocus();
                },
              ),
            ),
          if (widget.isMobileLayout) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: 8.0),
              child: _buildMarkdownChips(),
            ),
          ],
          Container(
            key: const ValueKey<String>('enuma-quick-capture-shell'),
            constraints: BoxConstraints(
              maxHeight: multi ? 320.0 : 60.0,
            ),
            decoration: BoxDecoration(
              color: EnumaTokens.hudElevated,
              borderRadius: BorderRadius.circular(barRadius),
              border: Border.all(
                color: _hasFocus
                    ? EnumaTokens.hairlineActive
                    : EnumaTokens.hairline,
                width: 1.15,
              ),
              boxShadow: const <BoxShadow>[
                BoxShadow(
                  color: Color(0x88000000),
                  blurRadius: 28.0,
                  offset: Offset(0, 12),
                ),
              ],
            ),
            padding: EdgeInsets.symmetric(
              horizontal: multi ? 14.0 : 12.0,
              vertical: multi ? 11.0 : 8.0,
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
                      const SizedBox(width: 10.0),
                      Expanded(
                        child: Focus(
                          onKeyEvent: _handleInputKey,
                          child: TextField(
                            key: const ValueKey<String>(
                              'enuma-quick-capture-input',
                            ),
                            controller: _controller,
                            focusNode: widget.focusNode,
                            autofocus: true,
                            minLines: multi ? 4 : 1,
                            maxLines: multi ? 11 : null,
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
                              fontSize: 13.5,
                              height: 1.48,
                            ),
                            cursorColor: EnumaTokens.starGold,
                            decoration: InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 4.0,
                              ),
                              hintText: multi
                                  ? '# 제목\n- 마크다운 문서를 작성하세요 (**강조**, `코드`, - [ ] 할 일)'
                                  : (widget.isMobileLayout
                                      ? '# 제목 또는 마크다운 메모 입력...'
                                      : '마크다운 생각 점화... (Enter 점화 · Shift+Enter 여러 줄 · Esc 닫기)'),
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
                      const SizedBox(width: 4.0),
                      Tooltip(
                        message: multi ? '한 줄 모드로 축소' : '멀티라인 마크다운으로 확장',
                        child: InkWell(
                          borderRadius:
                              BorderRadius.circular(EnumaTokens.pillRadius),
                          onTap: () {
                            setState(() {
                              _manualExpanded = !multi;
                            });
                            _persistDraftNow();
                            widget.focusNode.requestFocus();
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(6.0),
                            child: Icon(
                              multi
                                  ? Icons.close_fullscreen
                                  : Icons.open_in_full,
                              size: 14.5,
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
                          label: widget.isMobileLayout ? '점화' : '점화 ↵',
                          onTap: _submit,
                        ),
                      ],
                      const SizedBox(width: 4.0),
                      InkWell(
                        key: const ValueKey<String>('enuma-capture-close'),
                        borderRadius:
                            BorderRadius.circular(EnumaTokens.pillRadius),
                        onTap: () {
                          _persistDraftNow();
                          widget.onClose();
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(6.0),
                          child: Icon(
                            Icons.close,
                            size: 15.5,
                            color: EnumaTokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (multi) ...<Widget>[
                  const SizedBox(height: 8.0),
                  Container(
                    padding: const EdgeInsets.only(top: 8.0),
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
                          Expanded(child: _buildMarkdownChips())
                        else
                          const Text(
                            'MARKDOWN · AUTO-SAVE',
                            style: TextStyle(
                              color: EnumaTokens.textMuted,
                              fontFamily: EnumaTokens.monoFont,
                              fontSize: 10.5,
                              letterSpacing: 0.5,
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
        ],
      ),
    );
  }
}

class _MarkdownChip extends StatelessWidget {
  final String label;
  final bool accent;
  final VoidCallback onTap;

  const _MarkdownChip({
    required this.label,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 4.5),
        decoration: BoxDecoration(
          color: const Color(0xD80A0F18),
          borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
          border: Border.all(
            color: accent ? const Color(0x77F59E0B) : EnumaTokens.hairline,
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
        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 5.5),
        decoration: BoxDecoration(
          color: enabled ? const Color(0x2CF59E0B) : const Color(0x1494A3B8),
          borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
          border: Border.all(
            color: enabled ? const Color(0x99F59E0B) : EnumaTokens.hairline,
            width: 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: enabled ? EnumaTokens.starGold : EnumaTokens.textMuted,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
