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

void SetRegistryStringValue(HKEY key, const wchar_t* name,
                            const std::wstring& value) {
  ::RegSetValueExW(
      key, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()),
      static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
}

void RegisterCustomUrlProtocol(const std::wstring& exe_path) {
  if (exe_path.empty()) return;

  HKEY proto_key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER,
                        L"Software\\Classes\\movieplatform", 0, nullptr, 0,
                        KEY_SET_VALUE, nullptr, &proto_key,
                        nullptr) == ERROR_SUCCESS) {
    SetRegistryStringValue(proto_key, nullptr, L"URL:Movie Platform Protocol");
    SetRegistryStringValue(proto_key, L"URL Protocol", L"");
    ::RegCloseKey(proto_key);
  }

  HKEY command_key = nullptr;
  if (::RegCreateKeyExW(
          HKEY_CURRENT_USER,
          L"Software\\Classes\\movieplatform\\shell\\open\\command", 0, nullptr,
          0, KEY_SET_VALUE, nullptr, &command_key, nullptr) == ERROR_SUCCESS) {
    std::wstring command = L"\"" + exe_path + L"\" \"%1\"";
    SetRegistryStringValue(command_key, nullptr, command);
    ::RegCloseKey(command_key);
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
    HWND existing = ::FindWindowW(kWindowClassName, kWindowTitle);
    if (existing != nullptr) {
      if (!initial_deep_link.empty()) {
        COPYDATASTRUCT cds{};
        cds.dwData = kDeepLinkCopyDataId;
        cds.cbData = static_cast<DWORD>(initial_deep_link.size());
        cds.lpData = initial_deep_link.data();
        ::SendMessageW(existing, WM_COPYDATA, 0,
                       reinterpret_cast<LPARAM>(&cds));
      }
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      }
      ::SetForegroundWindow(existing);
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
