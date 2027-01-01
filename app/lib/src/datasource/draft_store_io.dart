import 'dart:convert';
import 'dart:io';

import 'draft_store_types.dart';

class FileDraftStore implements DraftStore {
  CaptureDraft? _captureDraft;
  final Map<int, DocEditDraft> _docDrafts = <int, DocEditDraft>{};
  int? _activeStarId;
  late final File? _file;

  FileDraftStore() {
    _file = _resolveDraftFile();
    _loadFromDisk();
  }

  static File? _resolveDraftFile() {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    final String? home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home == null || home.isEmpty) {
      return null;
    }
    return File('$home/.local/share/enuma/data/drafts_v1.json');
  }

  void _loadFromDisk() {
    final File? f = _file;
    if (f == null || !f.existsSync()) {
      return;
    }
    try {
      final Map<String, dynamic> root =
          jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final Map<String, dynamic>? cap =
          root['capture'] as Map<String, dynamic>?;
      if (cap != null) {
        final CaptureDraft d = CaptureDraft.fromJson(cap);
        if (!d.isEmpty) {
          _captureDraft = d;
        }
      }
      _activeStarId = (root['active_star_id'] as num?)?.toInt();
      final List<dynamic>? docs = root['docs'] as List<dynamic>?;
      if (docs != null) {
        for (final dynamic item in docs) {
          final DocEditDraft d =
              DocEditDraft.fromJson(item as Map<String, dynamic>);
          if (d.body.trim().isNotEmpty) {
            _docDrafts[d.starId] = d;
          }
        }
      }
    } catch (_) {}
  }

  void _flushToDisk() {
    final File? f = _file;
    if (f == null) {
      return;
    }
    try {
      f.parent.createSync(recursive: true);
      final Map<String, dynamic> payload = <String, dynamic>{
        'capture': _captureDraft?.toJson(),
        'active_star_id': _activeStarId,
        'docs': _docDrafts.values
            .map((DocEditDraft d) => d.toJson())
            .toList(growable: false),
      };
      f.writeAsStringSync(jsonEncode(payload), flush: true);
    } catch (_) {}
  }

  @override
  CaptureDraft? loadCaptureDraft() => _captureDraft;

  @override
  void saveCaptureDraft(CaptureDraft? draft) {
    if (draft == null || draft.isEmpty) {
      _captureDraft = null;
    } else {
      _captureDraft = draft;
    }
    _flushToDisk();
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
    _flushToDisk();
  }

  @override
  List<DocEditDraft> listPendingDocDrafts() =>
      _docDrafts.values.toList(growable: false);

  @override
  int? loadActiveEditingStarId() => _activeStarId;

  @override
  void saveActiveEditingStarId(int? starId) {
    _activeStarId = starId;
    _flushToDisk();
  }
}

DraftStore createPlatformDraftStore() => FileDraftStore();
