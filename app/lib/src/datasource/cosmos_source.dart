import 'cosmos_models.dart';
import 'cosmos_source_stub.dart'
    if (dart.library.ffi) 'cosmos_source_native.dart'
    if (dart.library.js_interop) 'cosmos_source_web.dart';

CosmosDataSource createCosmosDataSource() => createPlatformCosmosDataSource();
