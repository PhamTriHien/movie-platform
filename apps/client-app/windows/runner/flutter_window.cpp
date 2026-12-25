#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"

constexpr ULONG_PTR kDeepLinkCopyDataId = 0x4D50444C;
constexpr wchar_t kWindowStateRegKey[] =
    L"Software\\MoviePlatform\\WindowState";
constexpr int kPipWidth = 480;
constexpr int kPipHeight = 270;
constexpr int kPipMargin = 20;
constexpr int kMinRestoreWidth = 640;
constexpr int kMinRestoreHeight = 360;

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

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetInitialDeepLink(std::string uri) {
  initial_deep_link_ = std::move(uri);
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }
  RestoreWindowState();

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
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
        bool enabled = false;
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          auto it = args->find(flutter::EncodableValue("enabled"));
          if (it != args->end()) {
            if (const auto* val = std::get_if<bool>(&it->second)) {
              enabled = *val;
            }
          }
        }

        if (call.method_name() == "setAlwaysOnTop") {
          SetAlwaysOnTop(enabled);
          result->Success();
        } else if (call.method_name() == "setFullscreen") {
          SetFullscreen(enabled);
          result->Success();
        } else if (call.method_name() == "setKeepScreenOn") {
          SetKeepScreenOn(enabled);
          result->Success();
        } else if (call.method_name() == "enterPictureInPicture") {
          const bool in_pip = TogglePictureInPicture();
          result->Success(flutter::EncodableValue(in_pip));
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

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetAlwaysOnTop(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  SetWindowPos(hwnd, enabled ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

void FlutterWindow::SetFullscreen(bool enabled) {
  HWND hwnd = GetHandle();
  if (!hwnd || enabled == is_fullscreen_) return;

  if (enabled) {
    saved_style_ = GetWindowLong(hwnd, GWL_STYLE);
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    if (GetWindowPlacement(hwnd, &saved_placement_)) {
      MONITORINFO mi{sizeof(MONITORINFO)};
      if (GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                         &mi)) {
        SetWindowLong(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
        SetWindowPos(
            hwnd, nullptr, mi.rcMonitor.left, mi.rcMonitor.top,
            mi.rcMonitor.right - mi.rcMonitor.left,
            mi.rcMonitor.bottom - mi.rcMonitor.top,
            SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        is_fullscreen_ = true;
      }
    }
  } else {
    SetWindowLong(hwnd, GWL_STYLE,
                  saved_style_ != 0 ? saved_style_ : WS_OVERLAPPEDWINDOW);
    SetWindowPlacement(hwnd, &saved_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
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
    saved_pip_style_ = GetWindowLong(hwnd, GWL_STYLE);
    saved_pip_topmost_ =
        (GetWindowLongPtr(hwnd, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0;
    saved_pip_placement_.length = sizeof(WINDOWPLACEMENT);
    if (!GetWindowPlacement(hwnd, &saved_pip_placement_)) {
      return false;
    }

    MONITORINFO mi{sizeof(MONITORINFO)};
    if (!GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                        &mi)) {
      return false;
    }

    const int x = mi.rcWork.right - kPipWidth - kPipMargin;
    const int y = mi.rcWork.bottom - kPipHeight - kPipMargin;
    SetWindowLong(hwnd, GWL_STYLE, WS_POPUP | WS_THICKFRAME | WS_VISIBLE);
    SetWindowPos(hwnd, HWND_TOPMOST, x, y, kPipWidth, kPipHeight,
                 SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    is_pip_ = true;
    return true;
  }

  SetWindowLong(hwnd, GWL_STYLE,
                saved_pip_style_ != 0 ? saved_pip_style_ : WS_OVERLAPPEDWINDOW);
  SetWindowPlacement(hwnd, &saved_pip_placement_);
  SetWindowPos(hwnd, saved_pip_topmost_ ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0,
               0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED);
  is_pip_ = false;
  return false;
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

  const int x = static_cast<int>(static_cast<INT32>(raw_x));
  const int y = static_cast<int>(static_cast<INT32>(raw_y));
  const int width = static_cast<int>(raw_w);
  const int height = static_cast<int>(raw_h);
  if (width < kMinRestoreWidth || height < kMinRestoreHeight) {
    return;
  }

  RECT bounds{x, y, x + width, y + height};
  if (::MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL) == nullptr) {
    return;
  }

  SetWindowPos(hwnd, nullptr, x, y, width, height,
               SWP_NOZORDER | SWP_NOACTIVATE);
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
  } else if (!GetWindowPlacement(hwnd, &placement)) {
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
  WriteRegistryDword(key, L"X", static_cast<DWORD>(static_cast<INT32>(rect.left)));
  WriteRegistryDword(key, L"Y", static_cast<DWORD>(static_cast<INT32>(rect.top)));
  WriteRegistryDword(key, L"Width", static_cast<DWORD>(width));
  WriteRegistryDword(key, L"Height", static_cast<DWORD>(height));
  WriteRegistryDword(key, L"Maximized",
                     placement.showCmd == SW_SHOWMAXIMIZED ? 1u : 0u);
  ::RegCloseKey(key);
}

void FlutterWindow::OnDestroy() {
  SaveWindowState();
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
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
