abstract class WindowControlPort {
  Future<void> setAlwaysOnTop(bool enabled);
  Future<void> setFullscreen(bool enabled);
  Future<bool> enterPictureInPicture();
  Future<void> setScreenBrightness(double brightness);
  Future<void> setKeepScreenOn(bool enabled);
}
