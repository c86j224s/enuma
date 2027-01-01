import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../datasource/cosmos_models.dart';
import '../datasource/draft_store.dart';
import '../theme/enuma_tokens.dart';
import 'quick_capture_bar.dart';

/// Soft-rounded Markdown Star Document Reader & Auto-Saving Inline Editor Sheet.
///
/// Automatically saves in-progress edits on typing pause (`600ms`), app backgrounding
/// (`AppLifecycleState.hidden`/`paused`/`inactive`), star switching, or sheet close.
class StarDocumentSheet extends StatefulWidget {
  final StarDocumentModel document;
  final DraftStore draftStore;
  final bool isMobileLayout;
  final bool initialEditing;
  final VoidCallback onClose;
  final VoidCallback? onLocateInCosmos;
  final Future<void> Function(int starId, String updatedBody) onSave;
  final Future<void> Function(int starId, int? colorRgb) onColorChange;
  final Future<void> Function(int starId) onDelete;
  final ValueChanged<int> onJumpToStar;

  const StarDocumentSheet({
    super.key,
    required this.document,
    required this.draftStore,
    required this.isMobileLayout,
    this.initialEditing = false,
    required this.onClose,
    this.onLocateInCosmos,
    required this.onSave,
    required this.onColorChange,
    required this.onDelete,
    required this.onJumpToStar,
  });

  @override
  State<StarDocumentSheet> createState() => _StarDocumentSheetState();
}

class _StarDocumentSheetState extends State<StarDocumentSheet>
    with WidgetsBindingObserver {
  static final RegExp _inlineMarkdownPattern = RegExp(
    r'(`[^`]+`|\*\*[^*]+\*\*|~~[^~]+~~|\*[^*\s][^*]*\*)',
  );

  late final TextEditingController _editController;
  final FocusNode _editFocus = FocusNode();
  Timer? _autoSaveTimer;

  bool _editing = false;
  bool _saving = false;
  bool _deleting = false;
  bool _dirty = false;
  String _lastPersistedBody = '';
  String _autoSaveBadge = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lastPersistedBody = widget.document.body;

    final DocEditDraft? pendingDraft =
        widget.draftStore.loadDocDraft(widget.document.id);
    if (pendingDraft != null &&
        pendingDraft.body.trim().isNotEmpty &&
        pendingDraft.body.trim() != widget.document.body.trim()) {
      _editController = TextEditingController(text: pendingDraft.body);
      _editing = true;
      _dirty = true;
      _autoSaveBadge = '초안 복원됨';
      _scheduleDebouncedAutoSave();
    } else {
      _editController = TextEditingController(text: widget.document.body);
      _editing = widget.initialEditing;
      if (_editing) {
        widget.draftStore.saveActiveEditingStarId(widget.document.id);
      }
    }

    _editController.addListener(_onEditorTextChanged);
  }

  @override
  void didUpdateWidget(covariant StarDocumentSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document.id != widget.document.id) {
      _flushPendingSaveFor(oldWidget.document.id);
      _lastPersistedBody = widget.document.body;
      final DocEditDraft? draft =
          widget.draftStore.loadDocDraft(widget.document.id);
      if (draft != null &&
          draft.body.trim().isNotEmpty &&
          draft.body.trim() != widget.document.body.trim()) {
        _editController.text = draft.body;
        _editing = true;
        _dirty = true;
        _autoSaveBadge = '초안 복원됨';
        _scheduleDebouncedAutoSave();
      } else {
        _editController.text = widget.document.body;
        _editing = false;
        _dirty = false;
        _autoSaveBadge = '';
        widget.draftStore.saveActiveEditingStarId(null);
      }
    } else if (!_editing && oldWidget.document.body != widget.document.body) {
      _lastPersistedBody = widget.document.body;
      _editController.text = widget.document.body;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_editing) {
        final String text = _editController.text;
        if (text.trim().isNotEmpty && text.trim() != _lastPersistedBody.trim()) {
          widget.draftStore.saveDocDraft(widget.document.id, text);
          widget.draftStore.saveActiveEditingStarId(widget.document.id);
          _flushPendingSaveFor(widget.document.id);
        }
      }
    }
  }

  void _onEditorTextChanged() {
    if (!_editing) {
      return;
    }
    final String text = _editController.text;
    final String trimmed = text.trim();
    if (trimmed.isEmpty || trimmed == _lastPersistedBody.trim()) {
      return;
    }
    _dirty = true;
    // Synchronous local draft backup so even sudden mobile tab eviction loses 0 chars
    widget.draftStore.saveDocDraft(widget.document.id, text);
    widget.draftStore.saveActiveEditingStarId(widget.document.id);
    if (_autoSaveBadge != '자동 저장 중…' && mounted) {
      setState(() {
        _autoSaveBadge = '자동 저장 중…';
      });
    }
    _scheduleDebouncedAutoSave();
  }

  void _scheduleDebouncedAutoSave() {
    _autoSaveTimer?.cancel();
    final int targetStarId = widget.document.id;
    _autoSaveTimer = Timer(const Duration(milliseconds: 600), () {
      _flushPendingSaveFor(targetStarId);
    });
  }

  Future<void> _flushPendingSaveFor(int starId) async {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
    if (!_dirty) {
      return;
    }
    final String next = _editController.text.trim();
    if (next.isEmpty || next == _lastPersistedBody.trim()) {
      _dirty = false;
      widget.draftStore.saveDocDraft(starId, null);
      return;
    }
    _dirty = false;
    _lastPersistedBody = next;
    if (mounted) {
      setState(() {
        _saving = true;
      });
    }
    try {
      await widget.onSave(starId, next);
      widget.draftStore.saveDocDraft(starId, null);
      if (mounted && widget.document.id == starId) {
        setState(() {
          _autoSaveBadge = '자동 저장됨 ✓';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  Future<void> _finishEditing() async {
    await _flushPendingSaveFor(widget.document.id);
    widget.draftStore.saveActiveEditingStarId(null);
    if (mounted) {
      setState(() {
        _editing = false;
        _autoSaveBadge = '';
      });
    }
  }

  Future<void> _handleCloseSheet() async {
    await _flushPendingSaveFor(widget.document.id);
    widget.draftStore.saveActiveEditingStarId(null);
    widget.onClose();
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    if (_dirty) {
      final String pending = _editController.text.trim();
      if (pending.isNotEmpty && pending != _lastPersistedBody.trim()) {
        widget.draftStore.saveDocDraft(widget.document.id, pending);
        widget.onSave(widget.document.id, pending).then((_) {
          widget.draftStore.saveDocDraft(widget.document.id, null);
        });
      }
    }
    WidgetsBinding.instance.removeObserver(this);
    _editController.removeListener(_onEditorTextChanged);
    _editController.dispose();
    _editFocus.dispose();
    super.dispose();
  }

  Future<void> _handleDelete() async {
    if (_deleting) {
      return;
    }
    _autoSaveTimer?.cancel();
    _dirty = false;
    widget.draftStore.saveDocDraft(widget.document.id, null);
    widget.draftStore.saveActiveEditingStarId(null);
    setState(() {
      _deleting = true;
    });
    try {
      await widget.onDelete(widget.document.id);
    } finally {
      if (mounted) {
        setState(() {
          _deleting = false;
        });
      }
    }
  }

  static String _formatEpoch(int epochMs) {
    final DateTime dt =
        DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}.${two(dt.month)}.${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  static TextSpan _parseInlineMarkdownSpans(String text, TextStyle baseStyle) {
    final List<InlineSpan> spans = <InlineSpan>[];
    int cursor = 0;

    for (final RegExpMatch match in _inlineMarkdownPattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final String token = match.group(0)!;
      if (token.startsWith('`') && token.endsWith('`')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: baseStyle.copyWith(
              color: EnumaTokens.starGold,
              backgroundColor: const Color(0x6606090E),
            ),
          ),
        );
      } else if (token.startsWith('**') && token.endsWith('**')) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: baseStyle.copyWith(
              fontWeight: FontWeight.w700,
              color: const Color(0xFFFFFFFF),
            ),
          ),
        );
      } else if (token.startsWith('~~') && token.endsWith('~~')) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: baseStyle.copyWith(
              decoration: TextDecoration.lineThrough,
              color: EnumaTokens.textMuted,
            ),
          ),
        );
      } else if (token.startsWith('*') && token.endsWith('*')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: baseStyle.copyWith(fontStyle: FontStyle.italic),
          ),
        );
      } else {
        spans.add(TextSpan(text: token));
      }
      cursor = match.end;
    }

    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return TextSpan(style: baseStyle, children: spans);
  }

  List<Widget> _renderMarkdownBlocks(String raw) {
    final List<Widget> out = <Widget>[];
    final List<String> lines = raw.split('\n');
    bool inCode = false;
    final List<String> codeBuffer = <String>[];

    const TextStyle bodyStyle = TextStyle(
      color: EnumaTokens.textPrimary,
      fontFamily: EnumaTokens.monoFont,
      fontFamilyFallback: EnumaTokens.monoFallback,
      fontSize: 13.0,
      height: 1.55,
    );

    for (final String line in lines) {
      final String trimmed = line.trimRight();
      final String leftTrimmed = trimmed.trimLeft();
      if (leftTrimmed.startsWith('```')) {
        if (inCode) {
          out.add(
            Container(
              width: double.infinity,
              margin: const EdgeInsets.symmetric(vertical: 6.0),
              padding: const EdgeInsets.all(12.0),
              decoration: BoxDecoration(
                color: const Color(0xFF06090E),
                borderRadius: BorderRadius.circular(12.0),
                border: Border.all(color: EnumaTokens.hairline, width: 1.0),
              ),
              child: SelectableText(
                codeBuffer.join('\n'),
                style: const TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontFamily: EnumaTokens.monoFont,
                  fontFamilyFallback: EnumaTokens.monoFallback,
                  fontSize: 12.0,
                  height: 1.45,
                ),
              ),
            ),
          );
          codeBuffer.clear();
          inCode = false;
        } else {
          inCode = true;
        }
        continue;
      }

      if (inCode) {
        codeBuffer.add(line);
        continue;
      }

      if (trimmed.trim().isEmpty) {
        out.add(const SizedBox(height: 8.0));
        continue;
      }

      if (leftTrimmed == '---' || leftTrimmed == '***') {
        out.add(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8.0),
            child: Divider(color: EnumaTokens.hairline, height: 1.0),
          ),
        );
        continue;
      }

      if (leftTrimmed.startsWith('# ')) {
        const TextStyle h1Style = TextStyle(
          color: EnumaTokens.textPrimary,
          fontFamily: EnumaTokens.monoFont,
          fontFamilyFallback: EnumaTokens.monoFallback,
          fontSize: 16.0,
          fontWeight: FontWeight.w700,
          height: 1.4,
        );
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 4.0, bottom: 6.0),
            child: SelectableText.rich(
              _parseInlineMarkdownSpans(leftTrimmed.substring(2), h1Style),
            ),
          ),
        );
      } else if (leftTrimmed.startsWith('## ')) {
        const TextStyle h2Style = TextStyle(
          color: EnumaTokens.starGold,
          fontFamily: EnumaTokens.monoFont,
          fontFamilyFallback: EnumaTokens.monoFallback,
          fontSize: 14.0,
          fontWeight: FontWeight.w600,
          height: 1.4,
        );
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 6.0, bottom: 4.0),
            child: SelectableText.rich(
              _parseInlineMarkdownSpans(leftTrimmed.substring(3), h2Style),
            ),
          ),
        );
      } else if (leftTrimmed.startsWith('### ')) {
        const TextStyle h3Style = TextStyle(
          color: Color(0xFFCBD5E1),
          fontFamily: EnumaTokens.monoFont,
          fontFamilyFallback: EnumaTokens.monoFallback,
          fontSize: 13.2,
          fontWeight: FontWeight.w600,
          height: 1.4,
        );
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 5.0, bottom: 3.0),
            child: SelectableText.rich(
              _parseInlineMarkdownSpans(leftTrimmed.substring(4), h3Style),
            ),
          ),
        );
      } else if (leftTrimmed.startsWith('>')) {
        final String quoteBody = leftTrimmed.substring(1).trimLeft();
        out.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 4.0),
            padding: const EdgeInsets.only(left: 10.0, top: 2.0, bottom: 2.0),
            decoration: const BoxDecoration(
              border: Border(
                left: BorderSide(color: Color(0x88F59E0B), width: 2.5),
              ),
            ),
            child: SelectableText.rich(
              _parseInlineMarkdownSpans(
                quoteBody,
                bodyStyle.copyWith(color: EnumaTokens.textSecondary),
              ),
            ),
          ),
        );
      } else if (leftTrimmed.startsWith('- [ ] ') ||
          leftTrimmed.startsWith('- [x] ') ||
          leftTrimmed.startsWith('- [X] ')) {
        final bool done = !leftTrimmed.startsWith('- [ ] ');
        final String taskText = leftTrimmed.substring(6);
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 3.0, right: 8.0),
                  child: Icon(
                    done
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 14.5,
                    color:
                        done ? EnumaTokens.starGold : EnumaTokens.textSecondary,
                  ),
                ),
                Expanded(
                  child: SelectableText.rich(
                    _parseInlineMarkdownSpans(
                      taskText,
                      done
                          ? bodyStyle.copyWith(
                              color: EnumaTokens.textMuted,
                              decoration: TextDecoration.lineThrough,
                            )
                          : bodyStyle,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      } else if (leftTrimmed.startsWith('- ') ||
          leftTrimmed.startsWith('* ') ||
          leftTrimmed.startsWith('+ ')) {
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Padding(
                  padding: EdgeInsets.only(top: 2.0, right: 8.0),
                  child: Text(
                    '•',
                    style: TextStyle(
                      color: EnumaTokens.starGold,
                      fontFamily: EnumaTokens.monoFont,
                      fontSize: 13.0,
                    ),
                  ),
                ),
                Expanded(
                  child: SelectableText.rich(
                    _parseInlineMarkdownSpans(
                      leftTrimmed.substring(2),
                      bodyStyle,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      } else {
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.0),
            child: SelectableText.rich(
              _parseInlineMarkdownSpans(trimmed, bodyStyle),
            ),
          ),
        );
      }
    }

    if (codeBuffer.isNotEmpty) {
      out.add(
        SelectableText(
          codeBuffer.join('\n'),
          style: const TextStyle(
            color: EnumaTokens.textSecondary,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 12.0,
          ),
        ),
      );
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final StarDocumentModel doc = widget.document;
    final Color nodeAccent = EnumaTokens.resolveNodeColor(
      customRgb: doc.colorRgb,
      clusterId: doc.clusterId,
    );

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: EnumaTokens.hudElevated,
        borderRadius: BorderRadius.circular(EnumaTokens.sheetRadius),
        border: Border.all(color: EnumaTokens.hairlineActive, width: 1.0),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x80000000),
            blurRadius: 28.0,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Header bar (clean colored sphere dot + auto-save status + actions)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 16.0,
              vertical: 11.0,
            ),
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: EnumaTokens.hairline, width: 1.0),
              ),
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 10.0,
                  height: 10.0,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: nodeAccent,
                  ),
                ),
                const SizedBox(width: 8.0),
                Expanded(
                  child: Text(
                    _editing && _autoSaveBadge.isNotEmpty
                        ? '#${doc.id} · $_autoSaveBadge'
                        : 'MARKDOWN #${doc.id} · ${_formatEpoch(doc.updatedEpochMs)}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _editing && _autoSaveBadge.isNotEmpty
                          ? EnumaTokens.starGold
                          : EnumaTokens.textMuted,
                      fontFamily: EnumaTokens.monoFont,
                      fontFamilyFallback: EnumaTokens.monoFallback,
                      fontSize: 11.0,
                    ),
                  ),
                ),
                if (widget.onLocateInCosmos != null) ...<Widget>[
                  GestureDetector(
                    key: const ValueKey<String>('enuma-doc-locate-cosmos'),
                    onTap: widget.onLocateInCosmos,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9.0,
                        vertical: 4.0,
                      ),
                      decoration: BoxDecoration(
                        borderRadius:
                            BorderRadius.circular(EnumaTokens.pillRadius),
                        border: Border.all(
                          color: EnumaTokens.hairline,
                          width: 1.0,
                        ),
                      ),
                      child: const Text(
                        '◎ 우주',
                        style: TextStyle(
                          color: EnumaTokens.textSecondary,
                          fontFamily: EnumaTokens.monoFont,
                          fontFamilyFallback: EnumaTokens.monoFallback,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6.0),
                ],
                if (!_editing) ...<Widget>[
                  GestureDetector(
                    key: const ValueKey<String>('enuma-doc-edit-button'),
                    onTap: () {
                      setState(() {
                        _editing = true;
                        _autoSaveBadge = '자동 저장 켜짐';
                      });
                      widget.draftStore.saveActiveEditingStarId(doc.id);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) {
                          _editFocus.requestFocus();
                        }
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10.0,
                        vertical: 4.0,
                      ),
                      decoration: BoxDecoration(
                        borderRadius:
                            BorderRadius.circular(EnumaTokens.pillRadius),
                        border: Border.all(
                          color: EnumaTokens.hairline,
                          width: 1.0,
                        ),
                      ),
                      child: const Text(
                        '편집',
                        style: TextStyle(
                          color: EnumaTokens.textPrimary,
                          fontFamily: EnumaTokens.monoFont,
                          fontFamilyFallback: EnumaTokens.monoFallback,
                          fontSize: 11.0,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6.0),
                  GestureDetector(
                    key: const ValueKey<String>('enuma-doc-delete-button'),
                    onTap: _deleting ? null : _handleDelete,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10.0,
                        vertical: 4.0,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x1FFB7185),
                        borderRadius:
                            BorderRadius.circular(EnumaTokens.pillRadius),
                        border: Border.all(
                          color: const Color(0x66FB7185),
                          width: 1.0,
                        ),
                      ),
                      child: const Text(
                        '삭제',
                        style: TextStyle(
                          color: EnumaTokens.dangerRose,
                          fontFamily: EnumaTokens.monoFont,
                          fontFamilyFallback: EnumaTokens.monoFallback,
                          fontSize: 11.0,
                        ),
                      ),
                    ),
                  ),
                ] else
                  GestureDetector(
                    key: const ValueKey<String>('enuma-doc-save-button'),
                    onTap: _saving ? null : _finishEditing,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11.0,
                        vertical: 4.0,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x2CF59E0B),
                        borderRadius:
                            BorderRadius.circular(EnumaTokens.pillRadius),
                        border: Border.all(
                          color: const Color(0x88F59E0B),
                          width: 1.0,
                        ),
                      ),
                      child: const Text(
                        '완료',
                        style: TextStyle(
                          color: EnumaTokens.starGold,
                          fontFamily: EnumaTokens.monoFont,
                          fontFamilyFallback: EnumaTokens.monoFallback,
                          fontSize: 11.0,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(width: 8.0),
                InkWell(
                  borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                  onTap: _handleCloseSheet,
                  child: const Padding(
                    padding: EdgeInsets.all(4.0),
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

          // Live Node Color Swatch Row
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 16.0,
              vertical: 8.0,
            ),
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: EnumaTokens.hairline, width: 1.0),
              ),
            ),
            child: Row(
              children: <Widget>[
                const Text(
                  'COLOR',
                  style: TextStyle(
                    color: EnumaTokens.textMuted,
                    fontFamily: EnumaTokens.monoFont,
                    fontSize: 10.5,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(width: 10.0),
                Expanded(
                  child: NodeColorPaletteRow(
                    selectedRgb: doc.colorRgb,
                    onSelect: (int? rgb) {
                      widget.onColorChange(doc.id, rgb);
                    },
                  ),
                ),
              ],
            ),
          ),

          // Tags row
          if (doc.tags.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16.0, 9.0, 16.0, 0.0),
              child: Wrap(
                spacing: 6.0,
                runSpacing: 5.0,
                children: doc.tags
                    .map(
                      (String tag) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8.5,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x55080D14),
                          borderRadius:
                              BorderRadius.circular(EnumaTokens.pillRadius),
                          border: Border.all(
                            color: EnumaTokens.hairline,
                            width: 1.0,
                          ),
                        ),
                        child: Text(
                          '#$tag',
                          style: const TextStyle(
                            color: EnumaTokens.textSecondary,
                            fontFamily: EnumaTokens.monoFont,
                            fontFamilyFallback: EnumaTokens.monoFallback,
                            fontSize: 11.0,
                          ),
                        ),
                      ),
                    )
                    .toList(growable: false),
              ),
            ),

          // Markdown document body or auto-saving multi-line editor
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: _editing
                  ? Focus(
                      onKeyEvent: (FocusNode node, KeyEvent event) {
                        if (event is KeyDownEvent) {
                          final Set<LogicalKeyboardKey> keys =
                              HardwareKeyboard.instance.logicalKeysPressed;
                          final bool cmdOrCtrl = keys
                                  .contains(LogicalKeyboardKey.metaLeft) ||
                              keys.contains(LogicalKeyboardKey.metaRight) ||
                              keys.contains(LogicalKeyboardKey.controlLeft) ||
                              keys.contains(LogicalKeyboardKey.controlRight);
                          if (cmdOrCtrl &&
                              event.logicalKey == LogicalKeyboardKey.enter) {
                            _finishEditing();
                            return KeyEventResult.handled;
                          }
                          if (event.logicalKey == LogicalKeyboardKey.escape) {
                            _finishEditing();
                            return KeyEventResult.handled;
                          }
                        }
                        return KeyEventResult.ignored;
                      },
                      child: TextField(
                        key: const ValueKey<String>('enuma-doc-editor-input'),
                        controller: _editController,
                        focusNode: _editFocus,
                        maxLines: null,
                        expands: true,
                        textAlignVertical: TextAlignVertical.top,
                        style: const TextStyle(
                          color: EnumaTokens.textPrimary,
                          fontFamily: EnumaTokens.monoFont,
                          fontFamilyFallback: EnumaTokens.monoFallback,
                          fontSize: 13.0,
                          height: 1.5,
                        ),
                        cursorColor: EnumaTokens.starGold,
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          isDense: true,
                        ),
                      ),
                    )
                  : SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: _renderMarkdownBlocks(doc.body),
                      ),
                    ),
            ),
          ),

          // Connected Synapses Strip
          if (doc.connectedStars.isNotEmpty)
            Container(
              padding: const EdgeInsets.fromLTRB(16.0, 9.0, 16.0, 12.0),
              decoration: const BoxDecoration(
                border: Border(
                  top: BorderSide(color: EnumaTokens.hairline, width: 1.0),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'SYNAPSES (${doc.connectedStars.length})',
                    style: const TextStyle(
                      color: EnumaTokens.textMuted,
                      fontFamily: EnumaTokens.monoFont,
                      fontSize: 10.5,
                      letterSpacing: 0.6,
                    ),
                  ),
                  const SizedBox(height: 6.0),
                  SizedBox(
                    height: 30.0,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: doc.connectedStars.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6.0),
                      itemBuilder: (BuildContext context, int index) {
                        final ConnectedStarItem c = doc.connectedStars[index];
                        final bool isAuto = c.synapseKind == 3;
                        return GestureDetector(
                          onTap: () => widget.onJumpToStar(c.starId),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10.0,
                              vertical: 5.0,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF080D14),
                              borderRadius:
                                  BorderRadius.circular(EnumaTokens.pillRadius),
                              border: Border.all(
                                color: isAuto
                                    ? const Color(0x6634D399)
                                    : EnumaTokens.hairline,
                                width: 1.0,
                              ),
                            ),
                            child: Text(
                              '${c.kindLabel} · ${c.title}',
                              style: TextStyle(
                                color: isAuto
                                    ? const Color(0xFFA7F3D0)
                                    : EnumaTokens.textPrimary,
                                fontFamily: EnumaTokens.monoFont,
                                fontFamilyFallback: EnumaTokens.monoFallback,
                                fontSize: 11.0,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
