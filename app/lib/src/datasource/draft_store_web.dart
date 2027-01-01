import 'dart:convert';
import 'dart:js_interop';

import 'draft_store_types.dart';

@JS('window.localStorage')
external _JSStorage get _localStorage;

extension type _JSStorage._(JSObject _) implements JSObject {
  external JSString? getItem(JSString key);
  external void setItem(JSString key, JSString value);
  external void removeItem(JSString key);
  external int get length;
  external JSString? key(int index);
}

class WebLocalStorageDraftStore implements DraftStore {
  static const String _kCaptureKey = 'enuma.draft.capture.v1';
  static const String _kActiveStarKey = 'enuma.draft.active_star.v1';
  static const String _kDocPrefix = 'enuma.draft.doc.v1.';

  @override
  CaptureDraft? loadCaptureDraft() {
    try {
      final JSString? raw = _localStorage.getItem(_kCaptureKey.toJS);
      if (raw == null) {
        return null;
      }
      final Map<String, dynamic> map =
          jsonDecode(raw.toDart) as Map<String, dynamic>;
      final CaptureDraft draft = CaptureDraft.fromJson(map);
      return draft.isEmpty ? null : draft;
    } catch (_) {
      return null;
    }
  }

  @override
  void saveCaptureDraft(CaptureDraft? draft) {
    try {
      if (draft == null || draft.isEmpty) {
        _localStorage.removeItem(_kCaptureKey.toJS);
      } else {
        _localStorage.setItem(
          _kCaptureKey.toJS,
          jsonEncode(draft.toJson()).toJS,
        );
      }
    } catch (_) {
      // Ignore storage quota / private mode restrictions gracefully.
    }
  }

  @override
  DocEditDraft? loadDocDraft(int starId) {
    try {
      final JSString? raw =
          _localStorage.getItem('$_kDocPrefix$starId'.toJS);
      if (raw == null) {
        return null;
      }
      return DocEditDraft.fromJson(
        jsonDecode(raw.toDart) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  void saveDocDraft(int starId, String? body) {
    try {
      final String key = '$_kDocPrefix$starId';
      if (body == null || body.trim().isEmpty) {
        _localStorage.removeItem(key.toJS);
      } else {
        final DocEditDraft draft = DocEditDraft(
          starId: starId,
          body: body,
          updatedEpochMs: DateTime.now().millisecondsSinceEpoch,
        );
        _localStorage.setItem(key.toJS, jsonEncode(draft.toJson()).toJS);
      }
    } catch (_) {}
  }

  @override
  List<DocEditDraft> listPendingDocDrafts() {
    final List<DocEditDraft> out = <DocEditDraft>[];
    try {
      final int len = _localStorage.length;
      for (int i = 0; i < len; i++) {
        final String? k = _localStorage.key(i)?.toDart;
        if (k != null && k.startsWith(_kDocPrefix)) {
          final JSString? raw = _localStorage.getItem(k.toJS);
          if (raw != null) {
            out.add(
              DocEditDraft.fromJson(
                jsonDecode(raw.toDart) as Map<String, dynamic>,
              ),
            );
          }
        }
      }
    } catch (_) {}
    return out;
  }

  @override
  int? loadActiveEditingStarId() {
    try {
      final JSString? raw = _localStorage.getItem(_kActiveStarKey.toJS);
      if (raw == null) {
        return null;
      }
      return int.tryParse(raw.toDart);
    } catch (_) {
      return null;
    }
  }

  @override
  void saveActiveEditingStarId(int? starId) {
    try {
      if (starId == null) {
        _localStorage.removeItem(_kActiveStarKey.toJS);
      } else {
        _localStorage.setItem(_kActiveStarKey.toJS, starId.toString().toJS);
      }
    } catch (_) {}
  }
}

DraftStore createPlatformDraftStore() => WebLocalStorageDraftStore();
