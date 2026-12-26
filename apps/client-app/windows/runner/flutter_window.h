#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <cstdint>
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
  struct TaskbarState;
  struct TrayState;

  void SetAlwaysOnTop(bool enabled);
  void SetFullscreen(bool enabled);
  void SetKeepScreenOn(bool enabled);
  void SetMinimizeToTray(bool enabled);
  bool TogglePictureInPicture();
  bool ExitPictureInPicture();
  void StartWindowDrag();
  void RestoreAndFocusWindow();
  bool MinimizeToTray();
  bool AddTrayIcon();
  void RemoveTrayIcon();
  void RestoreFromTray();
  void ShowTrayContextMenu();
  void InitializeTaskbar();
  void ShutdownTaskbar();
  void UpdateTaskbarButtons();
  void UpdateTaskbarProgress(uint64_t position_ms, uint64_t duration_ms,
                             bool is_playing);
  void ClearTaskbarProgress();
  void EmitPictureInPictureChanged(bool in_pip);
  void EmitMediaCommand(const char* command);
  bool InitializeSmtc();
  void ShutdownSmtc();
  bool UpdateSmtcMetadata(const flutter::EncodableValue* arguments);
  void UpdateSmtcPlaybackState(bool is_playing);
  bool UpdateSmtcTimeline(const flutter::EncodableValue* arguments);
  void QueueSmtcArtworkDownload(const std::string& artwork_url);
  void HandleSmtcArtworkDownloaded(uint32_t generation);
  void ApplySmtcThumbnailFromFile(const std::wstring& file_path,
                                  const std::string& fallback_url,
                                  uint32_t generation);
  void ApplySmtcThumbnailFromUri(const std::string& url);
  void HandleSmtcThumbnailReady(uint32_t generation);
  void RestoreWindowState();
  void SaveWindowState();

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      deep_link_channel_;
  std::unique_ptr<SmtcState> smtc_;
  std::unique_ptr<TaskbarState> taskbar_;
  std::unique_ptr<TrayState> tray_;
  std::string initial_deep_link_;
  UINT taskbar_button_created_msg_ = 0;
  UINT taskbar_recreated_msg_ = 0;
  bool is_fullscreen_ = false;
  bool is_pip_ = false;
  bool pending_maximize_ = false;
  bool saved_pip_topmost_ = false;
  bool window_state_saved_ = false;
  bool minimize_to_tray_ = false;
  bool was_maximized_before_tray_ = false;
  bool has_media_metadata_ = false;
  bool is_media_playing_ = false;
  bool can_go_next_ = false;
  bool can_go_previous_ = false;
  uint64_t last_position_ms_ = 0;
  uint64_t last_duration_ms_ = 0;
  WINDOWPLACEMENT saved_placement_{sizeof(WINDOWPLACEMENT)};
  LONG saved_style_ = 0;
  WINDOWPLACEMENT saved_pip_placement_{sizeof(WINDOWPLACEMENT)};
  LONG saved_pip_style_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
