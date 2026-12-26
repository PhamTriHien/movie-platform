#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "win32_window.h"

class FlutterWindow : public Win32Window {
 public:
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  void SetInitialDeepLink(std::string uri);

 protected:
  bool OnCreate() override;
  void OnClose() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  struct SmtcState;

  void SetAlwaysOnTop(bool enabled);
  void SetFullscreen(bool enabled);
  void SetKeepScreenOn(bool enabled);
  bool TogglePictureInPicture();
  bool ExitPictureInPicture();
  void StartWindowDrag();
  void EmitPictureInPictureChanged(bool in_pip);
  void EmitMediaCommand(const char* command);
  bool InitializeSmtc();
  void ShutdownSmtc();
  bool UpdateSmtcMetadata(const flutter::EncodableValue* arguments);
  void UpdateSmtcPlaybackState(bool is_playing);
  void RestoreWindowState();
  void SaveWindowState();

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      deep_link_channel_;
  std::unique_ptr<SmtcState> smtc_;
  std::string initial_deep_link_;
  bool is_fullscreen_ = false;
  bool is_pip_ = false;
  bool pending_maximize_ = false;
  bool saved_pip_topmost_ = false;
  bool window_state_saved_ = false;
  WINDOWPLACEMENT saved_placement_{sizeof(WINDOWPLACEMENT)};
  LONG saved_style_ = 0;
  WINDOWPLACEMENT saved_pip_placement_{sizeof(WINDOWPLACEMENT)};
  LONG saved_pip_style_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
