class CaptureDraft {
  final String body;
  final int? colorRgb;
  final bool multiLine;
  final int updatedEpochMs;

  const CaptureDraft({
    required this.body,
    this.colorRgb,
    this.multiLine = false,
    required this.updatedEpochMs,
  });

  bool get isEmpty => body.trim().isEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'body': body,
        'color_rgb': colorRgb,
        'multi_line': multiLine,
        'updated_epoch_ms': updatedEpochMs,
      };

  factory CaptureDraft.fromJson(Map<String, dynamic> json) {
    final num? rawColor = json['color_rgb'] as num?;
    return CaptureDraft(
      body: (json['body'] as String?) ?? '',
      colorRgb: rawColor?.toInt(),
      multiLine: (json['multi_line'] as bool?) ?? false,
      updatedEpochMs:
          (json['updated_epoch_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

class DocEditDraft {
  final int starId;
  final String body;
  final int updatedEpochMs;

  const DocEditDraft({
    required this.starId,
    required this.body,
    required this.updatedEpochMs,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'star_id': starId,
        'body': body,
        'updated_epoch_ms': updatedEpochMs,
      };

  factory DocEditDraft.fromJson(Map<String, dynamic> json) {
    return DocEditDraft(
      starId: (json['star_id'] as num).toInt(),
      body: (json['body'] as String?) ?? '',
      updatedEpochMs:
          (json['updated_epoch_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Synchronous-first cross-platform draft persistence store so mobile backgrounding,
/// tab eviction, or accidental modal close never loses in-progress Markdown edits.
abstract interface class DraftStore {
  CaptureDraft? loadCaptureDraft();
  void saveCaptureDraft(CaptureDraft? draft);

  DocEditDraft? loadDocDraft(int starId);
  void saveDocDraft(int starId, String? body);
  List<DocEditDraft> listPendingDocDrafts();

  int? loadActiveEditingStarId();
  void saveActiveEditingStarId(int? starId);
}
