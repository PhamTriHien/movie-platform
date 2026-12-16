export 'inline_embed_player_navigation.dart';
export 'inline_embed_player_stub.dart'
    if (dart.library.io) 'inline_embed_player_io.dart'
    if (dart.library.js_interop) 'inline_embed_player_web.dart';
