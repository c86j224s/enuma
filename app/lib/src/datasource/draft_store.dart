export 'draft_store_types.dart';

import 'draft_store_stub.dart'
    if (dart.library.io) 'draft_store_io.dart'
    if (dart.library.js_interop) 'draft_store_web.dart';
import 'draft_store_types.dart';

DraftStore createDraftStore() => createPlatformDraftStore();
