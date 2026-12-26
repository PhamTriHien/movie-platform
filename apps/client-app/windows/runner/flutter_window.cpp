#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <roapi.h>
#include <SystemMediaTransportControlsInterop.h>
#include <windows.foundation.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <windowsx.h>
#include <wrl.h>
#include <wrl/event.h>

#include <algorithm>
#include <cmath>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr ULONG_PTR kDeepLinkCopyDataId = 0x4D50444C;
constexpr UINT kSmtcMediaCommandMessage = WM_APP + 0x42;
constexpr wchar_t kWindowStateRegKey[] =
    L"Software\\MoviePlatform\\WindowState";
constexpr int kPipWidth = 480;
constexpr int kPipHeight = 270;
constexpr int kPipMargin = 20;
constexpr int kPipGripHeightDip = 36;
constexpr int kPipButtonZoneWidthDip = 112;
constexpr int kMinRestoreWidth = 640;
constexpr int kMinRestoreHeight = 360;

using SmtcButtonPressedHandler = ABI::Windows::Foundation::ITypedEventHandler<
    ABI::Windows::Media::SystemMediaTransportControls*,
    ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs*>;

bool ReadRegistryDword(const wchar_t* name, DWORD* out_value) {
  DWORD size = sizeof(DWORD);
  return ::RegGetValueW(HKEY_CURRENT_USER, kWindowStateRegKey, name,
                        RRF_RT_REG_DWORD, nullptr, out_value,
                        &size) == ERROR_SUCCESS;
}

void WriteRegistryDword(HKEY key, const wchar_t* name, DWORD value) {
  ::RegSetValueExW(key, name, 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&value), sizeof(value));
}

bool ExtractBoolArg(const flutter::EncodableValue* arguments, const char* key,
                    bool default_value = false) {
  if (arguments == nullptr) {
    return default_value;
  }
  if (const auto* direct = std::get_if<bool>(arguments)) {
    return *direct;
  }
  if (const auto* args = std::get_if<flutter::EncodableMap>(arguments)) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<bool>(&it->second)) {
        return *val;
      }
    }
  }
  return default_value;
}

std::optional<bool> ExtractOptionalBoolArg(
    const flutter::EncodableValue* arguments, const char* key) {
  if (arguments == nullptr) {
    return std::nullopt;
  }
  if (const auto* args = std::get_if<flutter::EncodableMap>(arguments)) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<bool>(&it->second)) {
        return *val;
      }
    }
  }
  return std::nullopt;
}

std::string ExtractStringArg(const flutter::EncodableValue* arguments,
                             const char* key) {
  if (arguments == nullptr) {
    return {};
  }
  if (const auto* args = std::get_if<flutter::EncodableMap>(arguments)) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<std::string>(&it->second)) {
        return *val;
      }
    }
  }
  return {};
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return {};
  }
  const int wide_len = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (wide_len <= 0) {
    return {};
  }
  std::wstring result(static_cast<size_t>(wide_len), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        result.data(), wide_len);
  return result;
}

bool StartsWithHttpScheme(const std::string& url) {
  return (url.size() > 7 && ::_strnicmp(url.c_str(), "http://", 7) == 0) ||
         (url.size() > 8 && ::_strnicmp(url.c_str(), "https://", 8) == 0);
}

}  // namespace

struct FlutterWindow::SmtcState {
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls>
      controls;
  Microsoft::WRL::ComPtr<
      ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater>
      display_updater;
  EventRegistrationToken button_token{};
  bool button_registered = false;
  bool ro_initialized = false;
  bool enabled = false;
  std::string last_artwork_url;
};

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  ShutdownSmtc();
}

void FlutterWindow::SetInitialDeepLink(std::string uri) {
  initial_deep_link_ = std::move(uri);
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }
  window_state_saved_ = false;
  RestoreWindowState();
  InitializeSmtc();

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.movieplatform/window_controls",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "setAlwaysOnTop") {
          SetAlwaysOnTop(ExtractBoolArg(call.arguments(), "enabled"));
          result->Success();
        } else if (method == "setFullscreen") {
          SetFullscreen(ExtractBoolArg(call.arguments(), "enabled"));
          result->Success();
        } else if (method == "setKeepScreenOn") {
          SetKeepScreenOn(ExtractBoolArg(call.arguments(), "enabled"));
          result->Success();
        } else if (method == "enterPictureInPicture") {
          const bool in_pip = TogglePictureInPicture();
          result->Success(flutter::EncodableValue(in_pip));
        } else if (method == "exitPictureInPicture") {
          const bool exited = ExitPictureInPicture();
          result->Success(flutter::EncodableValue(exited));
        } else if (method == "isFullscreen") {
          result->Success(flutter::EncodableValue(is_fullscreen_));
        } else if (method == "isPictureInPicture") {
          result->Success(flutter::EncodableValue(is_pip_));
        } else if (method == "startWindowDrag") {
          StartWindowDrag();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setPipPlaybackState") {
          if (const auto is_playing =
                  ExtractOptionalBoolArg(call.arguments(), "isPlaying")) {
            UpdateSmtcPlaybackState(*is_playing);
          }
          result->Success(flutter::EncodableValue(true));
        } else if (method == "updateMediaMetadata") {
          const bool updated = UpdateSmtcMetadata(call.arguments());
          result->Success(flutter::EncodableValue(updated));
        } else {
          result->NotImplemented();
        }
      });

  deep_link_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.movieplatform/deep_links",
          &flutter::StandardMethodCodec::GetInstance());
  deep_link_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "getInitialLink") {
          if (initial_deep_link_.empty()) {
            result->Success(flutter::EncodableValue());
          } else {
            auto link = initial_deep_link_;
            initial_deep_link_.clear();
            result->Success(flutter::EncodableValue(link));
          }
        } else {
          result->NotImplemented();
        }
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (pending_maximize_) {
      pending_maximize_ = false;
      HWND hwnd = GetHandle();
      if (hwnd) {
        ::ShowWindow(hwnd, SW_SHOWMAXIMIZED);
        return;
      }
    }
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetAlwaysOnTop(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  ::SetWindowPos(hwnd, enabled ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

void FlutterWindow::SetFullscreen(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd || enabled == is_fullscreen_) return;

  if (enabled) {
    if (is_pip_) {
      ExitPictureInPicture();
    }
    saved_style_ = ::GetWindowLong(hwnd, GWL_STYLE);
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    if (::GetWindowPlacement(hwnd, &saved_placement_)) {
      MONITORINFO mi{sizeof(MONITORINFO)};
      if (::GetMonitorInfo(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                           &mi)) {
        ::SetWindowLong(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
        ::SetWindowPos(
            hwnd, nullptr, mi.rcMonitor.left, mi.rcMonitor.top,
            mi.rcMonitor.right - mi.rcMonitor.left,
            mi.rcMonitor.bottom - mi.rcMonitor.top,
            SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        is_fullscreen_ = true;
      }
    }
  } else {
    ::SetWindowLong(hwnd, GWL_STYLE,
                    saved_style_ != 0 ? saved_style_ : WS_OVERLAPPEDWINDOW);
    ::SetWindowPlacement(hwnd, &saved_placement_);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                       SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
}

void FlutterWindow::SetKeepScreenOn(bool enabled) {
  ::SetThreadExecutionState(
      enabled ? (ES_CONTINUOUS | ES_DISPLAY_REQUIRED) : ES_CONTINUOUS);
}

bool FlutterWindow::TogglePictureInPicture() {
  HWND hwnd = GetHandle();
  if (!hwnd) return false;

  if (!is_pip_) {
    if (is_fullscreen_) {
      SetFullscreen(false);
    }
    saved_pip_style_ = ::GetWindowLong(hwnd, GWL_STYLE);
    saved_pip_topmost_ =
        (::GetWindowLongPtr(hwnd, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0;
    saved_pip_placement_.length = sizeof(WINDOWPLACEMENT);
    if (!::GetWindowPlacement(hwnd, &saved_pip_placement_)) {
      return false;
    }

    MONITORINFO mi{sizeof(MONITORINFO)};
    if (!::GetMonitorInfo(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                          &mi)) {
      return false;
    }

    const UINT raw_dpi = FlutterDesktopGetDpiForHWND(hwnd);
    const double dpi_scale =
        (raw_dpi > 0 ? static_cast<double>(raw_dpi) : 96.0) / 96.0;
    const int work_width = mi.rcWork.right - mi.rcWork.left;
    const int work_height = mi.rcWork.bottom - mi.rcWork.top;
    const int pip_margin =
        std::max(1, static_cast<int>(std::lround(kPipMargin * dpi_scale)));
    int pip_width =
        std::max(240, static_cast<int>(std::lround(kPipWidth * dpi_scale)));
    int pip_height =
        std::max(135, static_cast<int>(std::lround(kPipHeight * dpi_scale)));
    const int max_pip_width = std::max(240, work_width - pip_margin * 2);
    const int max_pip_height = std::max(135, work_height - pip_margin * 2);
    if (pip_width > max_pip_width || pip_height > max_pip_height) {
      const double fit_scale = std::min(
          static_cast<double>(max_pip_width) / static_cast<double>(pip_width),
          static_cast<double>(max_pip_height) /
              static_cast<double>(pip_height));
      pip_width = std::max(
          240, static_cast<int>(std::lround(pip_width * fit_scale)));
      pip_height = std::max(
          135, static_cast<int>(std::lround(pip_height * fit_scale)));
    }
    const int x = mi.rcWork.right - pip_width - pip_margin;
    const int y = mi.rcWork.bottom - pip_height - pip_margin;
    ::SetWindowLong(hwnd, GWL_STYLE, WS_POPUP | WS_THICKFRAME | WS_VISIBLE);
    ::SetWindowPos(hwnd, HWND_TOPMOST, x, y, pip_width, pip_height,
                   SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    is_pip_ = true;
    EmitPictureInPictureChanged(true);
    return true;
  }

  ExitPictureInPicture();
  return false;
}

bool FlutterWindow::ExitPictureInPicture() {
  HWND hwnd = GetHandle();
  if (!hwnd || !is_pip_) return false;

  ::SetWindowLong(
      hwnd, GWL_STYLE,
      saved_pip_style_ != 0 ? saved_pip_style_ : WS_OVERLAPPEDWINDOW);
  ::SetWindowPlacement(hwnd, &saved_pip_placement_);
  ::SetWindowPos(hwnd, saved_pip_topmost_ ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0,
                 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED);
  is_pip_ = false;
  EmitPictureInPictureChanged(false);
  return true;
}

void FlutterWindow::StartWindowDrag() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  ::ReleaseCapture();
  ::SendMessageW(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
}

void FlutterWindow::EmitPictureInPictureChanged(bool in_pip) {
  if (!window_channel_) return;
  window_channel_->InvokeMethod(
      "onPictureInPictureModeChanged",
      std::make_unique<flutter::EncodableValue>(in_pip));
}

void FlutterWindow::EmitMediaCommand(const char* command) {
  if (!window_channel_ || command == nullptr) return;
  window_channel_->InvokeMethod(
      "onMediaCommand",
      std::make_unique<flutter::EncodableValue>(std::string(command)));
}

bool FlutterWindow::InitializeSmtc() {
  if (smtc_ && smtc_->controls) {
    return true;
  }
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }

  auto state = std::make_unique<SmtcState>();
  const HRESULT ro_hr = ::RoInitialize(RO_INIT_SINGLETHREADED);
  if (SUCCEEDED(ro_hr)) {
    state->ro_initialized = true;
  } else if (ro_hr != RPC_E_CHANGED_MODE) {
    return false;
  }

  Microsoft::WRL::Wrappers::HStringReference smtc_class_id(
      RuntimeClass_Windows_Media_SystemMediaTransportControls);
  Microsoft::WRL::ComPtr<ISystemMediaTransportControlsInterop> interop;
  HRESULT hr = ::RoGetActivationFactory(
      smtc_class_id.Get(), IID_PPV_ARGS(&interop));
  if (FAILED(hr) || !interop) {
    if (state->ro_initialized) {
      ::RoUninitialize();
    }
    return false;
  }

  hr = interop->GetForWindow(hwnd, IID_PPV_ARGS(&state->controls));
  if (FAILED(hr) || !state->controls) {
    if (state->ro_initialized) {
      ::RoUninitialize();
    }
    return false;
  }

  state->controls->get_DisplayUpdater(&state->display_updater);
  state->controls->put_IsEnabled(FALSE);
  state->controls->put_IsPlayEnabled(TRUE);
  state->controls->put_IsPauseEnabled(TRUE);
  state->controls->put_IsStopEnabled(TRUE);
  state->controls->put_IsNextEnabled(FALSE);
  state->controls->put_IsPreviousEnabled(FALSE);

  auto callback = Microsoft::WRL::Callback<SmtcButtonPressedHandler>(
      [hwnd](ABI::Windows::Media::ISystemMediaTransportControls* /*sender*/,
             ABI::Windows::Media::
                 ISystemMediaTransportControlsButtonPressedEventArgs* args)
          -> HRESULT {
        if (args == nullptr) {
          return S_OK;
        }
        ABI::Windows::Media::SystemMediaTransportControlsButton button{};
        if (SUCCEEDED(args->get_Button(&button))) {
          ::PostMessageW(hwnd, kSmtcMediaCommandMessage,
                         static_cast<WPARAM>(button), 0);
        }
        return S_OK;
      });
  if (callback) {
    if (SUCCEEDED(state->controls->add_ButtonPressed(
            callback.Get(), &state->button_token))) {
      state->button_registered = true;
    }
  }

  smtc_ = std::move(state);
  return true;
}

void FlutterWindow::ShutdownSmtc() {
  if (!smtc_) {
    return;
  }
  if (smtc_->controls) {
    if (smtc_->button_registered) {
      smtc_->controls->remove_ButtonPressed(smtc_->button_token);
      smtc_->button_registered = false;
    }
    smtc_->controls->put_PlaybackStatus(
        ABI::Windows::Media::MediaPlaybackStatus_Closed);
    smtc_->controls->put_IsEnabled(FALSE);
  }
  smtc_->display_updater.Reset();
  smtc_->controls.Reset();
  const bool should_uninit = smtc_->ro_initialized;
  smtc_.reset();
  if (should_uninit) {
    ::RoUninitialize();
  }
}

bool FlutterWindow::UpdateSmtcMetadata(
    const flutter::EncodableValue* arguments) {
  if (!InitializeSmtc() || !smtc_ || !smtc_->controls) {
    return false;
  }

  const std::string title = ExtractStringArg(arguments, "title");
  std::string subtitle = ExtractStringArg(arguments, "subtitle");
  if (subtitle.empty()) {
    subtitle = ExtractStringArg(arguments, "artist");
  }
  if (subtitle.empty()) {
    subtitle = ExtractStringArg(arguments, "album");
  }
  const std::string artwork_url = ExtractStringArg(arguments, "artworkUrl");
  const bool is_playing = ExtractBoolArg(arguments, "isPlaying", false);
  const bool can_go_next = ExtractBoolArg(arguments, "canGoNext", false);
  const bool can_go_previous =
      ExtractBoolArg(arguments, "canGoPrevious", false);

  if (title.empty()) {
    smtc_->enabled = false;
    smtc_->last_artwork_url.clear();
    smtc_->controls->put_PlaybackStatus(
        ABI::Windows::Media::MediaPlaybackStatus_Closed);
    smtc_->controls->put_IsEnabled(FALSE);
    if (smtc_->display_updater) {
      smtc_->display_updater->ClearAll();
      smtc_->display_updater->Update();
    }
    return true;
  }

  smtc_->enabled = true;
  smtc_->controls->put_IsEnabled(TRUE);
  smtc_->controls->put_IsPlayEnabled(TRUE);
  smtc_->controls->put_IsPauseEnabled(TRUE);
  smtc_->controls->put_IsStopEnabled(TRUE);
  smtc_->controls->put_IsNextEnabled(can_go_next ? TRUE : FALSE);
  smtc_->controls->put_IsPreviousEnabled(can_go_previous ? TRUE : FALSE);
  smtc_->controls->put_PlaybackStatus(
      is_playing ? ABI::Windows::Media::MediaPlaybackStatus_Playing
                 : ABI::Windows::Media::MediaPlaybackStatus_Paused);

  if (smtc_->display_updater) {
    smtc_->display_updater->put_Type(
        ABI::Windows::Media::MediaPlaybackType_Video);
    Microsoft::WRL::ComPtr<ABI::Windows::Media::IVideoDisplayProperties>
        video_props;
    if (SUCCEEDED(smtc_->display_updater->get_VideoProperties(&video_props)) &&
        video_props) {
      const std::wstring wide_title = Utf8ToWide(title);
      Microsoft::WRL::Wrappers::HString title_hs;
      if (SUCCEEDED(title_hs.Set(wide_title.c_str(),
                                 static_cast<unsigned int>(wide_title.size())))) {
        video_props->put_Title(title_hs.Get());
      }
      const std::wstring wide_subtitle = Utf8ToWide(subtitle);
      Microsoft::WRL::Wrappers::HString subtitle_hs;
      if (SUCCEEDED(subtitle_hs.Set(
              wide_subtitle.c_str(),
              static_cast<unsigned int>(wide_subtitle.size())))) {
        video_props->put_Subtitle(subtitle_hs.Get());
      }
    }

    if (artwork_url != smtc_->last_artwork_url) {
      smtc_->last_artwork_url = artwork_url;
      if (StartsWithHttpScheme(artwork_url)) {
        const std::wstring wide_url = Utf8ToWide(artwork_url);
        Microsoft::WRL::Wrappers::HString url_hs;
        Microsoft::WRL::ComPtr<
            ABI::Windows::Foundation::IUriRuntimeClassFactory>
            uri_factory;
        Microsoft::WRL::ComPtr<ABI::Windows::Foundation::IUriRuntimeClass> uri;
        Microsoft::WRL::ComPtr<
            ABI::Windows::Storage::Streams::IRandomAccessStreamReferenceStatics>
            stream_statics;
        Microsoft::WRL::ComPtr<
            ABI::Windows::Storage::Streams::IRandomAccessStreamReference>
            thumbnail_ref;
        Microsoft::WRL::Wrappers::HStringReference uri_class_id(
            RuntimeClass_Windows_Foundation_Uri);
        Microsoft::WRL::Wrappers::HStringReference stream_class_id(
            RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference);
        if (SUCCEEDED(url_hs.Set(wide_url.c_str(),
                                 static_cast<unsigned int>(wide_url.size()))) &&
            SUCCEEDED(::RoGetActivationFactory(
                uri_class_id.Get(), IID_PPV_ARGS(&uri_factory))) &&
            uri_factory &&
            SUCCEEDED(uri_factory->CreateUri(url_hs.Get(), &uri)) && uri &&
            SUCCEEDED(::RoGetActivationFactory(
                stream_class_id.Get(), IID_PPV_ARGS(&stream_statics))) &&
            stream_statics &&
            SUCCEEDED(stream_statics->CreateFromUri(uri.Get(),
                                                    &thumbnail_ref)) &&
            thumbnail_ref) {
          smtc_->display_updater->put_Thumbnail(thumbnail_ref.Get());
        }
      } else {
        smtc_->display_updater->put_Thumbnail(nullptr);
      }
    }

    smtc_->display_updater->Update();
  }
  return true;
}

void FlutterWindow::UpdateSmtcPlaybackState(bool is_playing) {
  if (!smtc_ || !smtc_->controls || !smtc_->enabled) {
    return;
  }
  smtc_->controls->put_PlaybackStatus(
      is_playing ? ABI::Windows::Media::MediaPlaybackStatus_Playing
                 : ABI::Windows::Media::MediaPlaybackStatus_Paused);
}

void FlutterWindow::RestoreWindowState() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;

  DWORD raw_x = 0;
  DWORD raw_y = 0;
  DWORD raw_w = 0;
  DWORD raw_h = 0;
  DWORD raw_max = 0;
  if (!ReadRegistryDword(L"X", &raw_x) || !ReadRegistryDword(L"Y", &raw_y) ||
      !ReadRegistryDword(L"Width", &raw_w) ||
      !ReadRegistryDword(L"Height", &raw_h)) {
    return;
  }
  ReadRegistryDword(L"Maximized", &raw_max);

  int x = static_cast<int>(static_cast<INT32>(raw_x));
  int y = static_cast<int>(static_cast<INT32>(raw_y));
  int width = static_cast<int>(raw_w);
  int height = static_cast<int>(raw_h);
  if (width < kMinRestoreWidth || height < kMinRestoreHeight) {
    return;
  }

  RECT saved_rect{x, y, x + width, y + height};
  HMONITOR monitor = ::MonitorFromRect(&saved_rect, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{sizeof(MONITORINFO)};
  if (monitor == nullptr || !::GetMonitorInfoW(monitor, &mi)) {
    return;
  }

  const int work_width = mi.rcWork.right - mi.rcWork.left;
  const int work_height = mi.rcWork.bottom - mi.rcWork.top;
  if (work_width <= 0 || work_height <= 0) {
    return;
  }

  const int min_width = std::min(kMinRestoreWidth, work_width);
  const int min_height = std::min(kMinRestoreHeight, work_height);
  width = std::clamp(width, min_width, work_width);
  height = std::clamp(height, min_height, work_height);

  const int work_offset_x = mi.rcWork.left - mi.rcMonitor.left;
  const int work_offset_y = mi.rcWork.top - mi.rcMonitor.top;
  const int ws_left = mi.rcWork.left - work_offset_x;
  const int ws_top = mi.rcWork.top - work_offset_y;
  const int ws_max_x = ws_left + work_width - width;
  const int ws_max_y = ws_top + work_height - height;
  x = std::clamp(x, ws_left, ws_max_x);
  y = std::clamp(y, ws_top, ws_max_y);

  WINDOWPLACEMENT placement{sizeof(WINDOWPLACEMENT)};
  ::GetWindowPlacement(hwnd, &placement);
  placement.length = sizeof(WINDOWPLACEMENT);
  placement.rcNormalPosition = RECT{x, y, x + width, y + height};
  placement.showCmd = SW_HIDE;
  ::SetWindowPlacement(hwnd, &placement);
  pending_maximize_ = (raw_max != 0);
}

void FlutterWindow::SaveWindowState() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;

  WINDOWPLACEMENT placement{sizeof(WINDOWPLACEMENT)};
  if (is_pip_) {
    placement = saved_pip_placement_;
  } else if (is_fullscreen_) {
    placement = saved_placement_;
  } else if (!::GetWindowPlacement(hwnd, &placement)) {
    return;
  }

  const RECT& rect = placement.rcNormalPosition;
  const int width = rect.right - rect.left;
  const int height = rect.bottom - rect.top;
  if (width < kMinRestoreWidth || height < kMinRestoreHeight) {
    return;
  }

  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return;
  }
  const bool is_maximized =
      (placement.showCmd == SW_SHOWMAXIMIZED) ||
      ((placement.flags & WPF_RESTORETOMAXIMIZED) != 0);
  WriteRegistryDword(key, L"X",
                     static_cast<DWORD>(static_cast<INT32>(rect.left)));
  WriteRegistryDword(key, L"Y",
                     static_cast<DWORD>(static_cast<INT32>(rect.top)));
  WriteRegistryDword(key, L"Width", static_cast<DWORD>(width));
  WriteRegistryDword(key, L"Height", static_cast<DWORD>(height));
  WriteRegistryDword(key, L"Maximized", is_maximized ? 1u : 0u);
  ::RegCloseKey(key);
  window_state_saved_ = true;
}

void FlutterWindow::OnClose() {
  SaveWindowState();
  Win32Window::OnClose();
}

void FlutterWindow::OnDestroy() {
  if (!window_state_saved_) {
    SaveWindowState();
  }
  ShutdownSmtc();
  SetKeepScreenOn(false);
  if (window_channel_) {
    window_channel_->SetMethodCallHandler(nullptr);
    window_channel_.reset();
  }
  if (deep_link_channel_) {
    deep_link_channel_->SetMethodCallHandler(nullptr);
    deep_link_channel_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_NCHITTEST: {
      if (is_pip_) {
        const LRESULT hit = ::DefWindowProcW(hwnd, message, wparam, lparam);
        if (hit == HTCLIENT) {
          POINT pt{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
          ::ScreenToClient(hwnd, &pt);
          RECT client_rect{};
          ::GetClientRect(hwnd, &client_rect);
          const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
          const int effective_dpi = dpi > 0 ? static_cast<int>(dpi) : 96;
          const int grip_height =
              ::MulDiv(kPipGripHeightDip, effective_dpi, 96);
          const int button_zone_width =
              ::MulDiv(kPipButtonZoneWidthDip, effective_dpi, 96);
          if (pt.y >= 0 && pt.y < grip_height &&
              pt.x < (client_rect.right - button_zone_width)) {
            return HTCAPTION;
          }
        }
        return hit;
      }
      break;
    }
    case kSmtcMediaCommandMessage: {
      const auto button =
          static_cast<ABI::Windows::Media::SystemMediaTransportControlsButton>(
              wparam);
      const char* media_command = nullptr;
      switch (button) {
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Play:
          media_command = "play";
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Pause:
          media_command = "pause";
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Stop:
          media_command = "stop";
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Next:
          media_command = "next";
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Previous:
          media_command = "previous";
          break;
        case ABI::Windows::Media::
            SystemMediaTransportControlsButton_FastForward:
          media_command = "seekForward";
          break;
        case ABI::Windows::Media::SystemMediaTransportControlsButton_Rewind:
          media_command = "seekBackward";
          break;
        default:
          break;
      }
      if (media_command != nullptr) {
        EmitMediaCommand(media_command);
      }
      return 0;
    }
    case WM_APPCOMMAND: {
      const int command = GET_APPCOMMAND_LPARAM(lparam);
      const char* media_command = nullptr;
      switch (command) {
        case APPCOMMAND_MEDIA_PLAY_PAUSE:
          media_command = "togglePlayPause";
          break;
        case APPCOMMAND_MEDIA_PLAY:
          media_command = "play";
          break;
        case APPCOMMAND_MEDIA_PAUSE:
          media_command = "pause";
          break;
        case APPCOMMAND_MEDIA_STOP:
          media_command = "stop";
          break;
        case APPCOMMAND_MEDIA_NEXTTRACK:
          media_command = "next";
          break;
        case APPCOMMAND_MEDIA_PREVIOUSTRACK:
          media_command = "previous";
          break;
        case APPCOMMAND_MEDIA_FAST_FORWARD:
          media_command = "seekForward";
          break;
        case APPCOMMAND_MEDIA_REWIND:
          media_command = "seekBackward";
          break;
        default:
          break;
      }
      if (media_command != nullptr) {
        EmitMediaCommand(media_command);
        return TRUE;
      }
      break;
    }
    case WM_COPYDATA: {
      if (lparam != 0) {
        const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
        if (cds->dwData == kDeepLinkCopyDataId && cds->lpData != nullptr &&
            cds->cbData > 0 && cds->cbData < 8192) {
          std::string uri(static_cast<const char*>(cds->lpData), cds->cbData);
          this->Show();
          if (deep_link_channel_) {
            deep_link_channel_->InvokeMethod(
                "onDeepLink", std::make_unique<flutter::EncodableValue>(uri));
          } else {
            initial_deep_link_ = std::move(uri);
          }
          return TRUE;
        }
      }
      break;
    }
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
