import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../datasource/cosmos_models.dart';
import '../theme/enuma_tokens.dart';
import 'quick_capture_bar.dart';

/// Non-modal Star Document Reader, Live Node Color Switcher, & Inline Multi-Line Editor Sheet.
class StarDocumentSheet extends StatefulWidget {
  final StarDocumentModel document;
  final bool isMobileLayout;
  final VoidCallback onClose;
  final Future<void> Function(int starId, String updatedBody) onSave;
  final Future<void> Function(int starId, int? colorRgb) onColorChange;
  final ValueChanged<int> onJumpToStar;

  const StarDocumentSheet({
    super.key,
    required this.document,
    required this.isMobileLayout,
    required this.onClose,
    required this.onSave,
    required this.onColorChange,
    required this.onJumpToStar,
  });

  @override
  State<StarDocumentSheet> createState() => _StarDocumentSheetState();
}

class _StarDocumentSheetState extends State<StarDocumentSheet> {
  late final TextEditingController _editController;
  final FocusNode _editFocus = FocusNode();
  bool _editing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _editController = TextEditingController(text: widget.document.body);
  }

  @override
  void didUpdateWidget(covariant StarDocumentSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document.id != widget.document.id ||
        (!_editing && oldWidget.document.body != widget.document.body)) {
      _editController.text = widget.document.body;
      _editing = false;
    }
  }

  @override
  void dispose() {
    _editController.dispose();
    _editFocus.dispose();
    super.dispose();
  }

  Future<void> _commitEdit() async {
    final String next = _editController.text.trim();
    if (next.isEmpty || _saving) {
      return;
    }
    setState(() {
      _saving = true;
    });
    try {
      await widget.onSave(widget.document.id, next);
      if (mounted) {
        setState(() {
          _editing = false;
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

  static String _formatEpoch(int epochMs) {
    final DateTime dt =
        DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}.${two(dt.month)}.${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  List<Widget> _renderMarkdownBlocks(String raw) {
    final List<Widget> out = <Widget>[];
    final List<String> lines = raw.split('\n');
    bool inCode = false;
    final List<String> codeBuffer = <String>[];

    for (final String line in lines) {
      final String trimmed = line.trimRight();
      if (trimmed.trimLeft().startsWith('```')) {
        if (inCode) {
          out.add(
            Container(
              width: double.infinity,
              margin: const EdgeInsets.symmetric(vertical: 6.0),
              padding: const EdgeInsets.all(10.0),
              decoration: BoxDecoration(
                color: const Color(0xFF06090E),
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

      if (trimmed.startsWith('# ')) {
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 4.0, bottom: 6.0),
            child: SelectableText(
              trimmed.substring(2),
              style: const TextStyle(
                color: EnumaTokens.textPrimary,
                fontFamily: EnumaTokens.monoFont,
                fontFamilyFallback: EnumaTokens.monoFallback,
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
        );
      } else if (trimmed.startsWith('## ')) {
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 6.0, bottom: 4.0),
            child: SelectableText(
              trimmed.substring(3),
              style: const TextStyle(
                color: EnumaTokens.starGold,
                fontFamily: EnumaTokens.monoFont,
                fontFamilyFallback: EnumaTokens.monoFallback,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
        );
      } else {
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.0),
            child: SelectableText(
              trimmed,
              style: const TextStyle(
                color: EnumaTokens.textPrimary,
                fontFamily: EnumaTokens.monoFont,
                fontFamilyFallback: EnumaTokens.monoFallback,
                fontSize: 13.0,
                height: 1.55,
              ),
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
      decoration: BoxDecoration(
        color: EnumaTokens.hudElevated,
        border: Border.all(color: EnumaTokens.hairlineActive, width: 1.0),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Header bar
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 14.0,
              vertical: 10.0,
            ),
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: EnumaTokens.hairline, width: 1.0),
              ),
            ),
            child: Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7.0,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: nodeAccent, width: 1.0),
                  ),
                  child: Text(
                    '◈ ${doc.constellationName}',
                    style: TextStyle(
                      color: nodeAccent,
                      fontFamily: EnumaTokens.monoFont,
                      fontFamilyFallback: EnumaTokens.monoFallback,
                      fontSize: 11.5,
                    ),
                  ),
                ),
                const SizedBox(width: 8.0),
                Expanded(
                  child: Text(
                    '${doc.isDocument ? 'DOCUMENT' : 'NODE'} #${doc.id} · ${_formatEpoch(doc.updatedEpochMs)}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: EnumaTokens.textMuted,
                      fontFamily: EnumaTokens.monoFont,
                      fontFamilyFallback: EnumaTokens.monoFallback,
                      fontSize: 11.0,
                    ),
                  ),
                ),
                if (!_editing)
                  GestureDetector(
                    onTap: () {
                      setState(() {
                        _editing = true;
                      });
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) {
                          _editFocus.requestFocus();
                        }
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8.0,
                        vertical: 3.0,
                      ),
                      decoration: BoxDecoration(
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
                  )
                else
                  GestureDetector(
                    onTap: _saving ? null : _commitEdit,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8.0,
                        vertical: 3.0,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x26F59E0B),
                        border: Border.all(
                          color: const Color(0x88F59E0B),
                          width: 1.0,
                        ),
                      ),
                      child: const Text(
                        '저장',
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
                  onTap: widget.onClose,
                  child: const Padding(
                    padding: EdgeInsets.all(2.0),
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
              horizontal: 14.0,
              vertical: 7.0,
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
              padding: const EdgeInsets.fromLTRB(14.0, 8.0, 14.0, 0.0),
              child: Wrap(
                spacing: 6.0,
                runSpacing: 4.0,
                children: doc.tags
                    .map(
                      (String tag) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.0,
                          vertical: 2.0,
                        ),
                        decoration: BoxDecoration(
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

          // Document body or multi-line editor
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(14.0),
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
                            _commitEdit();
                            return KeyEventResult.handled;
                          }
                          if (event.logicalKey == LogicalKeyboardKey.escape) {
                            setState(() {
                              _editController.text = doc.body;
                              _editing = false;
                            });
                            return KeyEventResult.handled;
                          }
                        }
                        return KeyEventResult.ignored;
                      },
                      child: TextField(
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
              padding: const EdgeInsets.fromLTRB(14.0, 8.0, 14.0, 10.0),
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
                    height: 28.0,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: doc.connectedStars.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6.0),
                      itemBuilder: (BuildContext context, int index) {
                        final ConnectedStarItem c = doc.connectedStars[index];
                        return GestureDetector(
                          onTap: () => widget.onJumpToStar(c.starId),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8.0,
                              vertical: 4.0,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF070B10),
                              border: Border.all(
                                color: EnumaTokens.hairline,
                                width: 1.0,
                              ),
                            ),
                            child: Text(
                              '${c.kindLabel} · ${c.title}',
                              style: const TextStyle(
                                color: EnumaTokens.textPrimary,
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
