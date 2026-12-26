#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cstring>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kWindowTitle[] = L"R\u1EA1p Phim Tr\u1EF1c Tuy\u1EBFn";
constexpr wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr wchar_t kSingleInstanceMutex[] =
    L"Local\\MoviePlatformClientSingleInstanceMutex";
constexpr ULONG_PTR kDeepLinkCopyDataId = 0x4D50444C;
constexpr ULONG_PTR kActivateCopyDataId = 0x4D504143;
constexpr DWORD kCopyDataTimeoutMs = 3000;
constexpr int kFindWindowMaxAttempts = 5;
constexpr DWORD kFindWindowRetryDelayMs = 100;
constexpr size_t kMaxExecutablePathChars = 32768;

std::wstring GetCurrentExecutablePath() {
  std::wstring buffer(MAX_PATH, L'\0');
  while (true) {
    const DWORD copied = ::GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (copied == 0) {
      return {};
    }
    if (copied < buffer.size()) {
      buffer.resize(copied);
      return buffer;
    }
    if (buffer.size() >= kMaxExecutablePathChars) {
      return {};
    }
    buffer.resize(buffer.size() * 2);
  }
}

bool ReadRegistryStringValue(HKEY root, const wchar_t* subkey,
                             const wchar_t* name, std::wstring* out_value) {
  DWORD cb_data = 0;
  LSTATUS status = ::RegGetValueW(root, subkey, name, RRF_RT_REG_SZ, nullptr,
                                  nullptr, &cb_data);
  if (status != ERROR_SUCCESS || cb_data < sizeof(wchar_t)) {
    return false;
  }
  std::wstring buffer((cb_data + sizeof(wchar_t) - 1) / sizeof(wchar_t), L'\0');
  status = ::RegGetValueW(root, subkey, name, RRF_RT_REG_SZ, nullptr,
                          buffer.data(), &cb_data);
  if (status != ERROR_SUCCESS) {
    return false;
  }
  while (!buffer.empty() && buffer.back() == L'\0') {
    buffer.pop_back();
  }
  if (out_value != nullptr) {
    *out_value = std::move(buffer);
  }
  return true;
}

void SetRegistryStringValue(HKEY key, const wchar_t* name,
                            const std::wstring& value) {
  ::RegSetValueExW(
      key, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()),
      static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
}

void RegisterCustomUrlProtocol(const std::wstring& exe_path) {
  if (exe_path.empty()) return;

  constexpr wchar_t kProtoSubkey[] = L"Software\\Classes\\movieplatform";
  constexpr wchar_t kIconSubkey[] =
      L"Software\\Classes\\movieplatform\\DefaultIcon";
  constexpr wchar_t kCommandSubkey[] =
      L"Software\\Classes\\movieplatform\\shell\\open\\command";
  const std::wstring expected_desc = L"URL:Movie Platform Protocol";
  const std::wstring expected_icon = L"\"" + exe_path + L"\",0";
  const std::wstring expected_command = L"\"" + exe_path + L"\" \"%1\"";

  std::wstring current_desc;
  std::wstring current_url_proto;
  std::wstring current_icon;
  std::wstring current_command;
  const bool proto_ok =
      ReadRegistryStringValue(HKEY_CURRENT_USER, kProtoSubkey, nullptr,
                              &current_desc) &&
      current_desc == expected_desc &&
      ReadRegistryStringValue(HKEY_CURRENT_USER, kProtoSubkey,
                              L"URL Protocol", &current_url_proto) &&
      current_url_proto.empty();
  const bool icon_ok =
      ReadRegistryStringValue(HKEY_CURRENT_USER, kIconSubkey, nullptr,
                              &current_icon) &&
      current_icon == expected_icon;
  const bool command_ok =
      ReadRegistryStringValue(HKEY_CURRENT_USER, kCommandSubkey, nullptr,
                              &current_command) &&
      current_command == expected_command;

  if (proto_ok && icon_ok && command_ok) {
    return;
  }

  if (!proto_ok) {
    HKEY proto_key = nullptr;
    if (::RegCreateKeyExW(HKEY_CURRENT_USER, kProtoSubkey, 0, nullptr, 0,
                          KEY_SET_VALUE, nullptr, &proto_key,
                          nullptr) == ERROR_SUCCESS) {
      SetRegistryStringValue(proto_key, nullptr, expected_desc);
      SetRegistryStringValue(proto_key, L"URL Protocol", L"");
      ::RegCloseKey(proto_key);
    }
  }

  if (!icon_ok) {
    HKEY icon_key = nullptr;
    if (::RegCreateKeyExW(HKEY_CURRENT_USER, kIconSubkey, 0, nullptr, 0,
                          KEY_SET_VALUE, nullptr, &icon_key,
                          nullptr) == ERROR_SUCCESS) {
      SetRegistryStringValue(icon_key, nullptr, expected_icon);
      ::RegCloseKey(icon_key);
    }
  }

  if (!command_ok) {
    HKEY command_key = nullptr;
    if (::RegCreateKeyExW(HKEY_CURRENT_USER, kCommandSubkey, 0, nullptr, 0,
                          KEY_SET_VALUE, nullptr, &command_key,
                          nullptr) == ERROR_SUCCESS) {
      SetRegistryStringValue(command_key, nullptr, expected_command);
      ::RegCloseKey(command_key);
    }
  }
}

std::string ExtractDeepLinkArg(const std::vector<std::string>& args) {
  for (const auto& arg : args) {
    if (arg.size() >= 16 &&
        ::_strnicmp(arg.c_str(), "movieplatform://", 16) == 0) {
      return arg;
    }
  }
  return {};
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  const std::wstring full_exe_path = GetCurrentExecutablePath();
  if (!full_exe_path.empty()) {
    const size_t last_slash = full_exe_path.find_last_of(L"\\/");
    if (last_slash != std::wstring::npos) {
      const std::wstring exe_dir = full_exe_path.substr(0, last_slash);
      ::SetCurrentDirectoryW(exe_dir.c_str());
    }
  }

  RegisterCustomUrlProtocol(full_exe_path);

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  std::string initial_deep_link = ExtractDeepLinkArg(command_line_arguments);

  HANDLE instance_mutex = ::CreateMutexW(nullptr, FALSE, kSingleInstanceMutex);
  if (instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = nullptr;
    for (int attempt = 0; attempt < kFindWindowMaxAttempts; ++attempt) {
      existing = ::FindWindowW(kWindowClassName, kWindowTitle);
      if (existing != nullptr) {
        break;
      }
      if (attempt + 1 < kFindWindowMaxAttempts) {
        ::Sleep(kFindWindowRetryDelayMs);
      }
    }
    if (existing != nullptr) {
      DWORD existing_pid = 0;
      ::GetWindowThreadProcessId(existing, &existing_pid);
      if (existing_pid != 0) {
        ::AllowSetForegroundWindow(existing_pid);
      }

      COPYDATASTRUCT cds{};
      if (!initial_deep_link.empty()) {
        cds.dwData = kDeepLinkCopyDataId;
        cds.cbData = static_cast<DWORD>(initial_deep_link.size());
        cds.lpData = initial_deep_link.data();
      } else {
        cds.dwData = kActivateCopyDataId;
        cds.cbData = 0;
        cds.lpData = nullptr;
      }

      DWORD_PTR send_result = 0;
      const LRESULT sent = ::SendMessageTimeoutW(
          existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds),
          SMTO_ABORTIFHUNG, kCopyDataTimeoutMs, &send_result);
      if (sent == 0) {
        if (::IsIconic(existing)) {
          ::ShowWindowAsync(existing, SW_RESTORE);
        } else if (!::IsWindowVisible(existing)) {
          ::ShowWindowAsync(existing, SW_SHOW);
        }
        ::SetForegroundWindow(existing);
      }
    }
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  if (!initial_deep_link.empty()) {
    window.SetInitialDeepLink(initial_deep_link);
  }
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(kWindowTitle, origin, size)) {
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (instance_mutex != nullptr) {
    ::CloseHandle(instance_mutex);
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
