import 'app_player_engine.dart';
import 'web_video_player_engine.dart';

AppPlayerEngine createPlatformPlayerEngine() => WebVideoPlayerEngine();
