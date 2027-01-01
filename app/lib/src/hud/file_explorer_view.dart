import 'package:flutter/material.dart';

import '../datasource/cosmos_models.dart';
import '../theme/enuma_tokens.dart';

enum _ExplorerFilterKind {
  all,
  documentsOnly,
  quickNotesOnly,
}

enum _ExplorerSortOrder {
  newestFirst,
  titleAsc,
}

/// Optional File Explorer View (`파일 탐색기 뷰`) — virtualized for 10,000+ notes,
/// allowing folder/type filtering, instant title filtering, sorting, and 1-click
/// jump back to the node's coordinates in the Cosmos Graph View.
class FileExplorerView extends StatefulWidget {
  final List<StarLabelItem> items;
  final int? selectedStarId;
  final bool isMobileLayout;
  final bool hasOpenDocumentPane;
  final ValueChanged<int> onSelectStar;
  final ValueChanged<int> onLocateInCosmos;
  final VoidCallback onCreateNew;

  const FileExplorerView({
    super.key,
    required this.items,
    required this.selectedStarId,
    required this.isMobileLayout,
    required this.hasOpenDocumentPane,
    required this.onSelectStar,
    required this.onLocateInCosmos,
    required this.onCreateNew,
  });

  @override
  State<FileExplorerView> createState() => _FileExplorerViewState();
}

class _FileExplorerViewState extends State<FileExplorerView> {
  final TextEditingController _filterController = TextEditingController();
  _ExplorerFilterKind _filterKind = _ExplorerFilterKind.all;
  _ExplorerSortOrder _sortOrder = _ExplorerSortOrder.newestFirst;

  @override
  void initState() {
    super.initState();
    _filterController.addListener(() {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  List<StarLabelItem> _computeFilteredItems() {
    final String q = _filterController.text.trim().toLowerCase();
    final Iterable<StarLabelItem> filtered = widget.items.where(
      (StarLabelItem item) {
        if (_filterKind == _ExplorerFilterKind.documentsOnly &&
            !item.isDocument) {
          return false;
        }
        if (_filterKind == _ExplorerFilterKind.quickNotesOnly &&
            item.isDocument) {
          return false;
        }
        if (q.isNotEmpty && !item.title.toLowerCase().contains(q)) {
          return false;
        }
        return true;
      },
    );

    final List<StarLabelItem> list = filtered.toList(growable: false);
    final List<StarLabelItem> sorted = List<StarLabelItem>.of(list);
    switch (_sortOrder) {
      case _ExplorerSortOrder.newestFirst:
        sorted.sort((StarLabelItem a, StarLabelItem b) => b.id.compareTo(a.id));
      case _ExplorerSortOrder.titleAsc:
        sorted.sort(
          (StarLabelItem a, StarLabelItem b) =>
              a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
    }
    return sorted;
  }

  Widget _buildFolderSidebar(int totalCount, int docCount, int noteCount) {
    return Container(
      width: 220.0,
      padding: const EdgeInsets.all(12.0),
      decoration: BoxDecoration(
        color: EnumaTokens.hudSurface,
        borderRadius: BorderRadius.circular(20.0),
        border: Border.all(color: EnumaTokens.hairline, width: 1.0),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Padding(
            padding: EdgeInsets.fromLTRB(8.0, 4.0, 8.0, 10.0),
            child: Text(
              'EXPLORER',
              style: TextStyle(
                color: EnumaTokens.textMuted,
                fontFamily: EnumaTokens.monoFont,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
              ),
            ),
          ),
          _FolderNavRow(
            icon: Icons.folder_open_rounded,
            label: '전체 문서',
            count: totalCount,
            selected: _filterKind == _ExplorerFilterKind.all,
            onTap: () => setState(() => _filterKind = _ExplorerFilterKind.all),
          ),
          const SizedBox(height: 4.0),
          _FolderNavRow(
            icon: Icons.description_outlined,
            label: '마크다운 (.md)',
            count: docCount,
            selected: _filterKind == _ExplorerFilterKind.documentsOnly,
            onTap: () => setState(
              () => _filterKind = _ExplorerFilterKind.documentsOnly,
            ),
          ),
          const SizedBox(height: 4.0),
          _FolderNavRow(
            icon: Icons.bolt_rounded,
            label: '짧은 메모',
            count: noteCount,
            selected: _filterKind == _ExplorerFilterKind.quickNotesOnly,
            onTap: () => setState(
              () => _filterKind = _ExplorerFilterKind.quickNotesOnly,
            ),
          ),
          const Spacer(),
          GestureDetector(
            onTap: widget.onCreateNew,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12.0,
                vertical: 9.0,
              ),
              decoration: BoxDecoration(
                color: const Color(0x26F59E0B),
                borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
                border: Border.all(
                  color: const Color(0x88F59E0B),
                  width: 1.0,
                ),
              ),
              alignment: Alignment.center,
              child: const Text(
                '+ 새 마크다운 작성',
                style: TextStyle(
                  color: EnumaTokens.starGold,
                  fontFamily: EnumaTokens.monoFont,
                  fontFamilyFallback: EnumaTokens.monoFallback,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileFilterChips(int totalCount, int docCount, int noteCount) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          _MobileFilterChip(
            label: '전체 ($totalCount)',
            selected: _filterKind == _ExplorerFilterKind.all,
            onTap: () => setState(() => _filterKind = _ExplorerFilterKind.all),
          ),
          const SizedBox(width: 6.0),
          _MobileFilterChip(
            label: '문서 .md ($docCount)',
            selected: _filterKind == _ExplorerFilterKind.documentsOnly,
            onTap: () => setState(
              () => _filterKind = _ExplorerFilterKind.documentsOnly,
            ),
          ),
          const SizedBox(width: 6.0),
          _MobileFilterChip(
            label: '짧은 메모 ($noteCount)',
            selected: _filterKind == _ExplorerFilterKind.quickNotesOnly,
            onTap: () => setState(
              () => _filterKind = _ExplorerFilterKind.quickNotesOnly,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int totalCount = widget.items.length;
    int docCount = 0;
    for (final StarLabelItem item in widget.items) {
      if (item.isDocument) {
        docCount++;
      }
    }
    final int noteCount = totalCount - docCount;
    final List<StarLabelItem> visibleItems = _computeFilteredItems();

    final double rightReserve =
        (!widget.isMobileLayout && widget.hasOpenDocumentPane) ? 464.0 : 14.0;

    return ColoredBox(
      key: const ValueKey<String>('enuma-file-explorer-view'),
      color: EnumaTokens.voidBlack,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            14.0,
            48.0,
            rightReserve,
            14.0,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (!widget.isMobileLayout) ...<Widget>[
                _buildFolderSidebar(totalCount, docCount, noteCount),
                const SizedBox(width: 12.0),
              ],
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: EnumaTokens.hudSurface,
                    borderRadius: BorderRadius.circular(20.0),
                    border: Border.all(color: EnumaTokens.hairline, width: 1.0),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      // Explorer Toolbar
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          14.0,
                          12.0,
                          14.0,
                          10.0,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            if (widget.isMobileLayout) ...<Widget>[
                              _buildMobileFilterChips(
                                totalCount,
                                docCount,
                                noteCount,
                              ),
                              const SizedBox(height: 10.0),
                            ],
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Container(
                                    height: 38.0,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12.0,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xCC070A10),
                                      borderRadius: BorderRadius.circular(
                                        EnumaTokens.pillRadius,
                                      ),
                                      border: Border.all(
                                        color: EnumaTokens.hairline,
                                        width: 1.0,
                                      ),
                                    ),
                                    child: Row(
                                      children: <Widget>[
                                        const Icon(
                                          Icons.search_rounded,
                                          size: 15.0,
                                          color: EnumaTokens.textMuted,
                                        ),
                                        const SizedBox(width: 8.0),
                                        Expanded(
                                          child: TextField(
                                            key: const ValueKey<String>(
                                              'enuma-explorer-filter-input',
                                            ),
                                            controller: _filterController,
                                            maxLines: 1,
                                            style: const TextStyle(
                                              color: EnumaTokens.textPrimary,
                                              fontFamily: EnumaTokens.monoFont,
                                              fontFamilyFallback:
                                                  EnumaTokens.monoFallback,
                                              fontSize: 12.5,
                                            ),
                                            cursorColor: EnumaTokens.starGold,
                                            decoration: const InputDecoration(
                                              isDense: true,
                                              border: InputBorder.none,
                                              hintText: '파일 이름 필터...',
                                              hintStyle: TextStyle(
                                                color: EnumaTokens.textMuted,
                                                fontFamily:
                                                    EnumaTokens.monoFont,
                                                fontFamilyFallback:
                                                    EnumaTokens.monoFallback,
                                                fontSize: 12.0,
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (_filterController.text.isNotEmpty)
                                          GestureDetector(
                                            onTap: _filterController.clear,
                                            child: const Icon(
                                              Icons.close_rounded,
                                              size: 14.5,
                                              color: EnumaTokens.textSecondary,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8.0),
                                GestureDetector(
                                  onTap: () {
                                    setState(() {
                                      _sortOrder = _sortOrder ==
                                              _ExplorerSortOrder.newestFirst
                                          ? _ExplorerSortOrder.titleAsc
                                          : _ExplorerSortOrder.newestFirst;
                                    });
                                  },
                                  child: Container(
                                    height: 38.0,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12.0,
                                    ),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: const Color(0xCC070A10),
                                      borderRadius: BorderRadius.circular(
                                        EnumaTokens.pillRadius,
                                      ),
                                      border: Border.all(
                                        color: EnumaTokens.hairline,
                                        width: 1.0,
                                      ),
                                    ),
                                    child: Text(
                                      _sortOrder ==
                                              _ExplorerSortOrder.newestFirst
                                          ? '↓ 최신순'
                                          : '↑ 이름순',
                                      style: const TextStyle(
                                        color: EnumaTokens.textSecondary,
                                        fontFamily: EnumaTokens.monoFont,
                                        fontFamilyFallback:
                                            EnumaTokens.monoFallback,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const Divider(color: EnumaTokens.hairline, height: 1.0),

                      // Virtualized File List
                      Expanded(
                        child: visibleItems.isEmpty
                            ? Center(
                                child: Text(
                                  '표시할 마크다운 문서가 없습니다.',
                                  style: const TextStyle(
                                    color: EnumaTokens.textMuted,
                                    fontFamily: EnumaTokens.monoFont,
                                    fontFamilyFallback:
                                        EnumaTokens.monoFallback,
                                    fontSize: 12.5,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.all(10.0),
                                itemCount: visibleItems.length,
                                itemBuilder: (BuildContext context, int index) {
                                  final StarLabelItem item =
                                      visibleItems[index];
                                  final bool selected =
                                      item.id == widget.selectedStarId;
                                  final Color dotColor =
                                      EnumaTokens.resolveNodeColor(
                                    customRgb: item.colorRgb,
                                    clusterId: item.clusterId,
                                  );

                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 4.0),
                                    child: Material(
                                      color: selected
                                          ? const Color(0x24F59E0B)
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(13.0),
                                      child: InkWell(
                                        key: ValueKey<String>(
                                          'enuma-explorer-item-${item.id}',
                                        ),
                                        borderRadius:
                                            BorderRadius.circular(13.0),
                                        onTap: () =>
                                            widget.onSelectStar(item.id),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12.0,
                                            vertical: 10.0,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(13.0),
                                            border: Border.all(
                                              color: selected
                                                  ? const Color(0x88F59E0B)
                                                  : const Color(0x00000000),
                                              width: 1.0,
                                            ),
                                          ),
                                          child: Row(
                                            children: <Widget>[
                                              Container(
                                                width: 9.0,
                                                height: 9.0,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: dotColor,
                                                ),
                                              ),
                                              const SizedBox(width: 10.0),
                                              Icon(
                                                item.isDocument
                                                    ? Icons.description_outlined
                                                    : Icons
                                                        .sticky_note_2_outlined,
                                                size: 16.0,
                                                color: selected
                                                    ? EnumaTokens.starGold
                                                    : EnumaTokens.textSecondary,
                                              ),
                                              const SizedBox(width: 10.0),
                                              Expanded(
                                                child: Text(
                                                  item.isDocument
                                                      ? '${item.title}.md'
                                                      : item.title,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: selected
                                                        ? EnumaTokens.starGold
                                                        : EnumaTokens
                                                            .textPrimary,
                                                    fontFamily:
                                                        EnumaTokens.monoFont,
                                                    fontFamilyFallback:
                                                        EnumaTokens
                                                            .monoFallback,
                                                    fontSize: 13.0,
                                                    fontWeight: selected
                                                        ? FontWeight.w600
                                                        : FontWeight.w400,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8.0),
                                              Text(
                                                '#${item.id}',
                                                style: const TextStyle(
                                                  color: EnumaTokens.textMuted,
                                                  fontFamily:
                                                      EnumaTokens.monoFont,
                                                  fontSize: 11.0,
                                                ),
                                              ),
                                              const SizedBox(width: 8.0),
                                              Tooltip(
                                                message: '우주 그래프에서 위치 보기',
                                                child: InkWell(
                                                  key: ValueKey<String>(
                                                    'enuma-explorer-locate-${item.id}',
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                    EnumaTokens.pillRadius,
                                                  ),
                                                  onTap: () => widget
                                                      .onLocateInCosmos(
                                                    item.id,
                                                  ),
                                                  child: Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8.5,
                                                      vertical: 3.5,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: const Color(
                                                        0x66070A10,
                                                      ),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        EnumaTokens.pillRadius,
                                                      ),
                                                      border: Border.all(
                                                        color: EnumaTokens
                                                            .hairline,
                                                        width: 1.0,
                                                      ),
                                                    ),
                                                    child: const Text(
                                                      '◎ 우주',
                                                      style: TextStyle(
                                                        color: EnumaTokens
                                                            .textSecondary,
                                                        fontFamily: EnumaTokens
                                                            .monoFont,
                                                        fontFamilyFallback:
                                                            EnumaTokens
                                                                .monoFallback,
                                                        fontSize: 10.5,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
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
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FolderNavRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  const _FolderNavRow({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.5),
        decoration: BoxDecoration(
          color: selected ? const Color(0x24F59E0B) : Colors.transparent,
          borderRadius: BorderRadius.circular(12.0),
          border: Border.all(
            color: selected
                ? const Color(0x77F59E0B)
                : const Color(0x00000000),
            width: 1.0,
          ),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              icon,
              size: 15.5,
              color: selected ? EnumaTokens.starGold : EnumaTokens.textSecondary,
            ),
            const SizedBox(width: 8.0),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color:
                      selected ? EnumaTokens.starGold : EnumaTokens.textPrimary,
                  fontFamily: EnumaTokens.monoFont,
                  fontFamilyFallback: EnumaTokens.monoFallback,
                  fontSize: 12.0,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            Text(
              count.toString(),
              style: TextStyle(
                color: selected ? EnumaTokens.starGold : EnumaTokens.textMuted,
                fontFamily: EnumaTokens.monoFont,
                fontSize: 11.0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MobileFilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _MobileFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 5.5),
        decoration: BoxDecoration(
          color: selected ? const Color(0x28F59E0B) : const Color(0x99070A10),
          borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
          border: Border.all(
            color: selected ? const Color(0x88F59E0B) : EnumaTokens.hairline,
            width: 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? EnumaTokens.starGold : EnumaTokens.textSecondary,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
