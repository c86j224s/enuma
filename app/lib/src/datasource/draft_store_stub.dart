import 'draft_store_types.dart';

class InMemoryDraftStore implements DraftStore {
  CaptureDraft? _captureDraft;
  final Map<int, DocEditDraft> _docDrafts = <int, DocEditDraft>{};
  int? _activeStarId;

  @override
  CaptureDraft? loadCaptureDraft() => _captureDraft;

  @override
  void saveCaptureDraft(CaptureDraft? draft) {
    if (draft == null || draft.isEmpty) {
      _captureDraft = null;
    } else {
      _captureDraft = draft;
    }
  }

  @override
  DocEditDraft? loadDocDraft(int starId) => _docDrafts[starId];

  @override
  void saveDocDraft(int starId, String? body) {
    if (body == null || body.trim().isEmpty) {
      _docDrafts.remove(starId);
    } else {
      _docDrafts[starId] = DocEditDraft(
        starId: starId,
        body: body,
        updatedEpochMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  @override
  List<DocEditDraft> listPendingDocDrafts() =>
      _docDrafts.values.toList(growable: false);

  @override
  int? loadActiveEditingStarId() => _activeStarId;

  @override
  void saveActiveEditingStarId(int? starId) {
    _activeStarId = starId;
  }
}

DraftStore createPlatformDraftStore() => InMemoryDraftStore();
