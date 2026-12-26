#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <objidl.h>
#include <roapi.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <SystemMediaTransportControlsInterop.h>
#include <windows.foundation.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <windowsx.h>
#include <winhttp.h>
#include <wrl.h>
#include <wrl/event.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <limits>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr ULONG_PTR kDeepLinkCopyDataId = 0x4D50444C;
constexpr ULONG_PTR kActivateCopyDataId = 0x4D504143;
constexpr UINT kSmtcMediaCommandMessage = WM_APP + 0x42;
constexpr UINT kSmtcSeekRequestedMessage = WM_APP + 0x43;
constexpr UINT kSmtcThumbnailReadyMessage = WM_APP + 0x45;
constexpr UINT kTrayIconCallbackMessage = WM_APP + 0x46;
constexpr wchar_t kWindowStateRegKey[] =
    L"Software\\MoviePlatform\\WindowState";
constexpr size_t kMaxSmtcArtworkBytes = 4u * 1024u * 1024u;
constexpr DWORD kSmtcArtworkTimeoutMs = 5000;
constexpr int64_t kTicksPerSecond = 10000000LL;
constexpr int64_t kTicksPerMillisecond = 10000LL;
constexpr int kPipWidth = 480;
constexpr int kPipHeight = 270;
constexpr int kPipMargin = 20;
constexpr int kPipGripHeightDip = 36;
constexpr int kPipButtonZoneWidthDip = 112;
constexpr int kMinRestoreWidth = 640;
constexpr int kMinRestoreHeight = 360;

constexpr UINT kThumbBtnPrevId = 1001;
constexpr UINT kThumbBtnPlayPauseId = 1002;
constexpr UINT kThumbBtnNextId = 1003;
constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayMenuOpenId = 2001;
constexpr UINT kTrayMenuPlayPauseId = 2002;
constexpr UINT kTrayMenuExitId = 2003;

constexpr wchar_t kTrayTooltip[] = L"R\u1EA1p Phim Tr\u1EF1c Tuy\u1EBFn";
constexpr wchar_t kThumbPrevTip[] = L"T\u1EADp tr\u01B0\u1EDBc";
constexpr wchar_t kThumbPlayPauseTip[] = L"Ph\u00E1t / T\u1EA1m d\u1EEBng";
constexpr wchar_t kThumbNextTip[] = L"T\u1EADp ti\u1EBFp theo";
constexpr wchar_t kTrayMenuOpenLabel[] = L"M\u1EDF R\u1EA1p Phim";
constexpr wchar_t kTrayMenuPlayPauseLabel[] =
    L"Ph\u00E1t / T\u1EA1m d\u1EEBng";
constexpr wchar_t kTrayMenuExitLabel[] = L"Tho\u00E1t";

using SmtcButtonPressedHandler = ABI::Windows::Foundation::ITypedEventHandler<
    ABI::Windows::Media::SystemMediaTransportControls*,
    ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs*>;
using SmtcPositionChangeHandler = ABI::Windows::Foundation::ITypedEventHandler<
    ABI::Windows::Media::SystemMediaTransportControls*,
    ABI::Windows::Media::PlaybackPositionChangeRequestedEventArgs*>;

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

std::optional<DWORD> ExtractPidArg(const flutter::EncodableValue* arguments,
                                   const char* key) {
  if (arguments == nullptr) {
    return std::nullopt;
  }
  auto to_pid =
      [](const flutter::EncodableValue& val) -> std::optional<DWORD> {
    if (const auto* v32 = std::get_if<int32_t>(&val)) {
      if (*v32 > 0) {
        return static_cast<DWORD>(*v32);
      }
    } else if (const auto* v64 = std::get_if<int64_t>(&val)) {
      if (*v64 > 0 &&
          *v64 <= static_cast<int64_t>(std::numeric_limits<DWORD>::max())) {
        return static_cast<DWORD>(*v64);
      }
    }
    return std::nullopt;
  };
  if (const auto direct = to_pid(*arguments)) {
    return direct;
  }
  if (const auto* args = std::get_if<flutter::EncodableMap>(arguments)) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      return to_pid(it->second);
    }
  }
  return std::nullopt;
}

double ExtractDoubleArg(const flutter::EncodableValue* arguments,
                        const char* key, double default_value = 0.0) {
  if (arguments == nullptr) {
    return default_value;
  }
  if (const auto* args = std::get_if<flutter::EncodableMap>(arguments)) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<double>(&it->second)) {
        return std::isfinite(*val) ? *val : default_value;
      }
      if (const auto* val = std::get_if<int32_t>(&it->second)) {
        return static_cast<double>(*val);
      }
      if (const auto* val = std::get_if<int64_t>(&it->second)) {
        return static_cast<double>(*val);
      }
    }
  }
  return default_value;
}

bool StartsWithHttpScheme(const std::string& url) {
  return (url.size() > 7 && ::_strnicmp(url.c_str(), "http://", 7) == 0) ||
         (url.size() > 8 && ::_strnicmp(url.c_str(), "https://", 8) == 0);
}

bool IsLoopbackHost(const std::wstring& host) {
  if (::_wcsicmp(host.c_str(), L"localhost") == 0 || host == L"127.0.0.1" ||
      host == L"::1" || host == L"[::1]") {
    return true;
  }
  return host.size() >= 4 && host.compare(0, 4, L"127.") == 0;
}

bool IsPublicHttpsUrl(const std::string& url) {
  if (url.size() <= 8 || ::_strnicmp(url.c_str(), "https://", 8) != 0) {
    return false;
  }
  const std::wstring wide_url = Utf8ToWide(url);
  if (wide_url.empty()) {
    return false;
  }
  URL_COMPONENTS uc{};
  uc.dwStructSize = sizeof(uc);
  uc.dwHostNameLength = static_cast<DWORD>(-1);
  if (!::WinHttpCrackUrl(wide_url.c_str(), static_cast<DWORD>(wide_url.size()),
                         0, &uc) ||
      uc.lpszHostName == nullptr || uc.dwHostNameLength == 0) {
    return false;
  }
  const std::wstring host(uc.lpszHostName, uc.dwHostNameLength);
  return !IsLoopbackHost(host);
}

struct SmtcArtworkContext {
  std::mutex mutex;
  std::condition_variable cv;
  std::atomic<bool> alive{true};
  std::atomic<uint32_t> generation{0};
  HWND hwnd = nullptr;
  std::string pending_url;
  uint32_t pending_generation = 0;
  Microsoft::WRL::AgileRef ready_thumbnail;
  std::string ready_thumbnail_fallback_url;
  uint32_t ready_thumbnail_generation = 0;

  std::mutex http_mutex;
  HINTERNET active_session = nullptr;
  HINTERNET active_connect = nullptr;
  HINTERNET active_request = nullptr;
};

void AbortActiveArtworkHttp(const std::shared_ptr<SmtcArtworkContext>& ctx) {
  if (!ctx) {
    return;
  }
  HINTERNET req = nullptr;
  HINTERNET conn = nullptr;
  HINTERNET sess = nullptr;
  {
    std::lock_guard<std::mutex> lock(ctx->http_mutex);
    req = ctx->active_request;
    ctx->active_request = nullptr;
    conn = ctx->active_connect;
    ctx->active_connect = nullptr;
    sess = ctx->active_session;
    ctx->active_session = nullptr;
  }
  if (req != nullptr) {
    ::WinHttpCloseHandle(req);
  }
  if (conn != nullptr) {
    ::WinHttpCloseHandle(conn);
  }
  if (sess != nullptr) {
    ::WinHttpCloseHandle(sess);
  }
}

class ScopedArtworkHttpCleanup {
 public:
  explicit ScopedArtworkHttpCleanup(std::shared_ptr<SmtcArtworkContext> ctx)
      : ctx_(std::move(ctx)) {}
  ~ScopedArtworkHttpCleanup() { AbortActiveArtworkHttp(ctx_); }

  ScopedArtworkHttpCleanup(const ScopedArtworkHttpCleanup&) = delete;
  ScopedArtworkHttpCleanup& operator=(const ScopedArtworkHttpCleanup&) = delete;

 private:
  std::shared_ptr<SmtcArtworkContext> ctx_;
};

struct AsyncWaitState {
  HANDLE event = nullptr;
  std::atomic<bool> succeeded{false};

  AsyncWaitState() : event(::CreateEventW(nullptr, TRUE, FALSE, nullptr)) {}
  ~AsyncWaitState() {
    if (event != nullptr) {
      ::CloseHandle(event);
    }
  }

  AsyncWaitState(const AsyncWaitState&) = delete;
  AsyncWaitState& operator=(const AsyncWaitState&) = delete;
};

bool DownloadArtworkToMemory(const std::string& url, uint32_t expected_gen,
                             const std::shared_ptr<SmtcArtworkContext>& ctx,
                             std::vector<uint8_t>* out_bytes) {
  if (out_bytes == nullptr || !ctx || !StartsWithHttpScheme(url)) {
    return false;
  }
  const std::wstring wide_url = Utf8ToWide(url);
  if (wide_url.empty()) {
    return false;
  }

  URL_COMPONENTS uc{};
  uc.dwStructSize = sizeof(uc);
  uc.dwHostNameLength = static_cast<DWORD>(-1);
  uc.dwUrlPathLength = static_cast<DWORD>(-1);
  uc.dwExtraInfoLength = static_cast<DWORD>(-1);
  if (!::WinHttpCrackUrl(wide_url.c_str(), static_cast<DWORD>(wide_url.size()),
                         0, &uc)) {
    return false;
  }
  if ((uc.nScheme != INTERNET_SCHEME_HTTP &&
       uc.nScheme != INTERNET_SCHEME_HTTPS) ||
      uc.lpszHostName == nullptr || uc.dwHostNameLength == 0) {
    return false;
  }

  const std::wstring host(uc.lpszHostName, uc.dwHostNameLength);
  std::wstring path_and_query;
  if (uc.lpszUrlPath != nullptr && uc.dwUrlPathLength > 0) {
    path_and_query.assign(uc.lpszUrlPath, uc.dwUrlPathLength);
  } else {
    path_and_query = L"/";
  }
  if (uc.lpszExtraInfo != nullptr && uc.dwExtraInfoLength > 0) {
    path_and_query.append(uc.lpszExtraInfo, uc.dwExtraInfoLength);
  }

  ScopedArtworkHttpCleanup http_cleanup(ctx);
  auto register_handle = [&](HINTERNET handle,
                             HINTERNET SmtcArtworkContext::*slot) -> bool {
    if (handle == nullptr) {
      return false;
    }
    bool accepted = false;
    {
      std::lock_guard<std::mutex> lock(ctx->http_mutex);
      if (ctx->alive.load() && ctx->generation.load() == expected_gen) {
        ctx.get()->*slot = handle;
        accepted = true;
      }
    }
    if (!accepted) {
      ::WinHttpCloseHandle(handle);
    }
    return accepted;
  };

  const DWORD access_type = IsLoopbackHost(host)
                                ? WINHTTP_ACCESS_TYPE_NO_PROXY
                                : WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY;
  HINTERNET session = ::WinHttpOpen(L"MoviePlatformClient/1.0", access_type,
                                    WINHTTP_NO_PROXY_NAME,
                                    WINHTTP_NO_PROXY_BYPASS, 0);
  if (session == nullptr && access_type == WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY) {
    session = ::WinHttpOpen(L"MoviePlatformClient/1.0",
                            WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                            WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  }
  if (!register_handle(session, &SmtcArtworkContext::active_session)) {
    return false;
  }

  ::WinHttpSetTimeouts(session, kSmtcArtworkTimeoutMs, kSmtcArtworkTimeoutMs,
                       kSmtcArtworkTimeoutMs, kSmtcArtworkTimeoutMs);

  HINTERNET connect = ::WinHttpConnect(session, host.c_str(), uc.nPort, 0);
  if (!register_handle(connect, &SmtcArtworkContext::active_connect)) {
    return false;
  }

  const DWORD request_flags =
      (uc.nScheme == INTERNET_SCHEME_HTTPS) ? WINHTTP_FLAG_SECURE : 0;
  HINTERNET request = ::WinHttpOpenRequest(
      connect, L"GET", path_and_query.c_str(), nullptr, WINHTTP_NO_REFERER,
      WINHTTP_DEFAULT_ACCEPT_TYPES, request_flags);
  if (!register_handle(request, &SmtcArtworkContext::active_request)) {
    return false;
  }

  if (!ctx->alive.load() || ctx->generation.load() != expected_gen) {
    return false;
  }

  if (!::WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
      !::WinHttpReceiveResponse(request, nullptr)) {
    return false;
  }

  DWORD status_code = 0;
  DWORD status_size = sizeof(status_code);
  if (!::WinHttpQueryHeaders(
          request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
          WINHTTP_HEADER_NAME_BY_INDEX, &status_code, &status_size,
          WINHTTP_NO_HEADER_INDEX) ||
      status_code < 200 || status_code >= 300) {
    return false;
  }

  DWORD content_length = 0;
  DWORD length_size = sizeof(content_length);
  const bool has_content_length =
      ::WinHttpQueryHeaders(
          request, WINHTTP_QUERY_CONTENT_LENGTH | WINHTTP_QUERY_FLAG_NUMBER,
          WINHTTP_HEADER_NAME_BY_INDEX, &content_length, &length_size,
          WINHTTP_NO_HEADER_INDEX) != FALSE;
  if (has_content_length && content_length > kMaxSmtcArtworkBytes) {
    return false;
  }

  std::vector<uint8_t> data;
  if (has_content_length && content_length > 0) {
    data.reserve(content_length);
  }
  std::vector<uint8_t> chunk(16384);
  while (true) {
    if (!ctx->alive.load() || ctx->generation.load() != expected_gen) {
      return false;
    }
    DWORD available = 0;
    if (!::WinHttpQueryDataAvailable(request, &available)) {
      return false;
    }
    if (available == 0) {
      break;
    }
    const DWORD to_read =
        static_cast<DWORD>(std::min<size_t>(available, chunk.size()));
    DWORD bytes_read = 0;
    if (!::WinHttpReadData(request, chunk.data(), to_read, &bytes_read)) {
      return false;
    }
    if (bytes_read == 0) {
      break;
    }
    if (data.size() + bytes_read > kMaxSmtcArtworkBytes) {
      return false;
    }
    data.insert(data.end(), chunk.begin(), chunk.begin() + bytes_read);
  }

  if (data.empty()) {
    return false;
  }
  *out_bytes = std::move(data);
  return true;
}

bool CreateThumbnailFromMemoryBytes(const std::vector<uint8_t>& bytes,
                                    Microsoft::WRL::AgileRef* out_agile_ref) {
  if (out_agile_ref == nullptr || bytes.empty() ||
      bytes.size() > kMaxSmtcArtworkBytes) {
    return false;
  }

  Microsoft::WRL::Wrappers::HStringReference mem_stream_class_id(
      RuntimeClass_Windows_Storage_Streams_InMemoryRandomAccessStream);
  Microsoft::WRL::ComPtr<IInspectable> stream_inspectable;
  Microsoft::WRL::ComPtr<ABI::Windows::Storage::Streams::IRandomAccessStream>
      stream;
  if (FAILED(::RoActivateInstance(mem_stream_class_id.Get(),
                                  &stream_inspectable)) ||
      !stream_inspectable || FAILED(stream_inspectable.As(&stream)) ||
      !stream) {
    return false;
  }

  Microsoft::WRL::ComPtr<ABI::Windows::Storage::Streams::IOutputStream>
      output_stream;
  if (FAILED(stream.As(&output_stream)) || !output_stream) {
    return false;
  }

  Microsoft::WRL::Wrappers::HStringReference writer_class_id(
      RuntimeClass_Windows_Storage_Streams_DataWriter);
  Microsoft::WRL::ComPtr<ABI::Windows::Storage::Streams::IDataWriterFactory>
      writer_factory;
  Microsoft::WRL::ComPtr<ABI::Windows::Storage::Streams::IDataWriter> writer;
  if (FAILED(::RoGetActivationFactory(writer_class_id.Get(),
                                      IID_PPV_ARGS(&writer_factory))) ||
      !writer_factory ||
      FAILED(writer_factory->CreateDataWriter(output_stream.Get(), &writer)) ||
      !writer) {
    return false;
  }

  if (FAILED(writer->WriteBytes(static_cast<UINT32>(bytes.size()),
                                const_cast<BYTE*>(bytes.data())))) {
    return false;
  }

  Microsoft::WRL::ComPtr<ABI::Windows::Foundation::IAsyncOperation<UINT32>>
      store_op;
  if (FAILED(writer->StoreAsync(&store_op)) || !store_op) {
    return false;
  }
  auto store_wait = std::make_shared<AsyncWaitState>();
  if (store_wait->event == nullptr) {
    return false;
  }
  auto store_handler = Microsoft::WRL::Callback<
      ABI::Windows::Foundation::IAsyncOperationCompletedHandler<UINT32>>(
      [store_wait](ABI::Windows::Foundation::IAsyncOperation<UINT32>* async_op,
                   ABI::Windows::Foundation::AsyncStatus status) -> HRESULT {
        UINT32 stored = 0;
        if (status == ABI::Windows::Foundation::AsyncStatus::Completed &&
            async_op != nullptr && SUCCEEDED(async_op->GetResults(&stored)) &&
            stored > 0) {
          store_wait->succeeded.store(true);
        }
        ::SetEvent(store_wait->event);
        return S_OK;
      });
  if (!store_handler || FAILED(store_op->put_Completed(store_handler.Get())) ||
      ::WaitForSingleObject(store_wait->event, kSmtcArtworkTimeoutMs) !=
          WAIT_OBJECT_0 ||
      !store_wait->succeeded.load()) {
    return false;
  }

  Microsoft::WRL::ComPtr<ABI::Windows::Foundation::IAsyncOperation<bool>>
      flush_op;
  if (FAILED(writer->FlushAsync(&flush_op)) || !flush_op) {
    return false;
  }
  auto flush_wait = std::make_shared<AsyncWaitState>();
  if (flush_wait->event == nullptr) {
    return false;
  }
  auto flush_handler = Microsoft::WRL::Callback<
      ABI::Windows::Foundation::IAsyncOperationCompletedHandler<bool>>(
      [flush_wait](ABI::Windows::Foundation::IAsyncOperation<bool>* async_op,
                   ABI::Windows::Foundation::AsyncStatus status) -> HRESULT {
        boolean flushed = FALSE;
        if (status == ABI::Windows::Foundation::AsyncStatus::Completed &&
            async_op != nullptr &&
            SUCCEEDED(async_op->GetResults(&flushed)) && flushed != FALSE) {
          flush_wait->succeeded.store(true);
        }
        ::SetEvent(flush_wait->event);
        return S_OK;
      });
  if (!flush_handler || FAILED(flush_op->put_Completed(flush_handler.Get())) ||
      ::WaitForSingleObject(flush_wait->event, kSmtcArtworkTimeoutMs) !=
          WAIT_OBJECT_0 ||
      !flush_wait->succeeded.load()) {
    return false;
  }

  Microsoft::WRL::ComPtr<ABI::Windows::Storage::Streams::IOutputStream>
      detached_stream;
  writer->DetachStream(&detached_stream);

  if (FAILED(stream->Seek(0))) {
    return false;
  }

  Microsoft::WRL::Wrappers::HStringReference stream_ref_class_id(
      RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference);
  Microsoft::WRL::ComPtr<
      ABI::Windows::Storage::Streams::IRandomAccessStreamReferenceStatics>
      stream_ref_statics;
  Microsoft::WRL::ComPtr<
      ABI::Windows::Storage::Streams::IRandomAccessStreamReference>
      thumbnail_ref;
  if (FAILED(::RoGetActivationFactory(stream_ref_class_id.Get(),
                                      IID_PPV_ARGS(&stream_ref_statics))) ||
      !stream_ref_statics ||
      FAILED(stream_ref_statics->CreateFromStream(stream.Get(),
                                                  &thumbnail_ref)) ||
      !thumbnail_ref) {
    return false;
  }

  return SUCCEEDED(Microsoft::WRL::AsAgile(thumbnail_ref.Get(), out_agile_ref));
}

enum class MediaGlyph { kPrevious, kPlay, kPause, kNext };

bool HitTestMediaGlyph(MediaGlyph glyph, double x, double y) {
  switch (glyph) {
    case MediaGlyph::kPlay:
      return x >= 0.26 && x <= 0.80 &&
             std::abs(y - 0.50) <= 0.32 * (0.80 - x) / (0.80 - 0.26);
    case MediaGlyph::kPause:
      return (y >= 0.18 && y <= 0.82) &&
             ((x >= 0.24 && x <= 0.42) || (x >= 0.58 && x <= 0.76));
    case MediaGlyph::kPrevious:
      return (x >= 0.18 && x <= 0.30 && y >= 0.20 && y <= 0.80) ||
             (x >= 0.34 && x <= 0.82 &&
              std::abs(y - 0.50) <= 0.30 * (x - 0.34) / (0.82 - 0.34));
    case MediaGlyph::kNext:
      return (x >= 0.70 && x <= 0.82 && y >= 0.20 && y <= 0.80) ||
             (x >= 0.18 && x <= 0.66 &&
              std::abs(y - 0.50) <= 0.30 * (0.66 - x) / (0.66 - 0.18));
  }
  return false;
}

bool IsSystemTaskbarLightTheme() {
  DWORD value = 0;
  DWORD size = sizeof(value);
  if (::RegGetValueW(
          HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
          L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &value,
          &size) == ERROR_SUCCESS) {
    return value != 0;
  }
  return false;
}

int GetSystemMetricsForWindowDpi(int index, HWND hwnd) {
  using GetSystemMetricsForDpiFn = int(WINAPI*)(int, UINT);
  static const auto fn = []() -> GetSystemMetricsForDpiFn {
    HMODULE user32 = ::GetModuleHandleW(L"user32.dll");
    if (user32 == nullptr) {
      return nullptr;
    }
    return reinterpret_cast<GetSystemMetricsForDpiFn>(
        ::GetProcAddress(user32, "GetSystemMetricsForDpi"));
  }();
  if (fn != nullptr) {
    const UINT dpi = hwnd != nullptr ? FlutterDesktopGetDpiForHWND(hwnd) : 96u;
    const int metric = fn(index, dpi > 0 ? dpi : 96u);
    if (metric > 0) {
      return metric;
    }
  }
  return ::GetSystemMetrics(index);
}

HICON CreateMediaGlyphIcon(MediaGlyph glyph, bool light_taskbar, HWND hwnd) {
  const int size =
      std::clamp(GetSystemMetricsForWindowDpi(SM_CXSMICON, hwnd), 16, 48);
  BITMAPV5HEADER bi{};
  bi.bV5Size = sizeof(BITMAPV5HEADER);
  bi.bV5Width = size;
  bi.bV5Height = -size;
  bi.bV5Planes = 1;
  bi.bV5BitCount = 32;
  bi.bV5Compression = BI_BITFIELDS;
  bi.bV5RedMask = 0x00FF0000;
  bi.bV5GreenMask = 0x0000FF00;
  bi.bV5BlueMask = 0x000000FF;
  bi.bV5AlphaMask = 0xFF000000;

  HDC screen_dc = ::GetDC(nullptr);
  if (screen_dc == nullptr) {
    return nullptr;
  }

  uint32_t* pixels = nullptr;
  HBITMAP color_bitmap = ::CreateDIBSection(
      screen_dc, reinterpret_cast<const BITMAPINFO*>(&bi), DIB_RGB_COLORS,
      reinterpret_cast<void**>(&pixels), nullptr, 0);
  ::ReleaseDC(nullptr, screen_dc);
  if (color_bitmap == nullptr || pixels == nullptr) {
    if (color_bitmap != nullptr) {
      ::DeleteObject(color_bitmap);
    }
    return nullptr;
  }

  const uint32_t fg = light_taskbar ? 32u : 245u;
  for (int py = 0; py < size; ++py) {
    for (int px = 0; px < size; ++px) {
      int hits = 0;
      for (int sy = 0; sy < 4; ++sy) {
        const double ny = (static_cast<double>(py) +
                           (static_cast<double>(sy) + 0.5) / 4.0) /
                          static_cast<double>(size);
        for (int sx = 0; sx < 4; ++sx) {
          const double nx = (static_cast<double>(px) +
                             (static_cast<double>(sx) + 0.5) / 4.0) /
                            static_cast<double>(size);
          if (HitTestMediaGlyph(glyph, nx, ny)) {
            ++hits;
          }
        }
      }
      const uint32_t alpha = static_cast<uint32_t>((hits * 255 + 8) / 16);
      const uint32_t premul = (fg * alpha + 127u) / 255u;
      pixels[py * size + px] =
          (alpha << 24) | (premul << 16) | (premul << 8) | premul;
    }
  }

  HBITMAP mask_bitmap = ::CreateBitmap(size, size, 1, 1, nullptr);
  if (mask_bitmap == nullptr) {
    ::DeleteObject(color_bitmap);
    return nullptr;
  }

  ICONINFO ii{};
  ii.fIcon = TRUE;
  ii.hbmMask = mask_bitmap;
  ii.hbmColor = color_bitmap;
  HICON icon = ::CreateIconIndirect(&ii);
  ::DeleteObject(color_bitmap);
  ::DeleteObject(mask_bitmap);
  return icon;
}

}  // namespace

struct FlutterWindow::SmtcState {
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls>
      controls;
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls2>
      controls2;
  Microsoft::WRL::ComPtr<
      ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater>
      display_updater;
  std::shared_ptr<SmtcArtworkContext> artwork_ctx;
  std::thread artwork_thread;
  EventRegistrationToken button_token{};
  EventRegistrationToken position_change_token{};
  bool button_registered = false;
  bool position_change_registered = false;
  bool ro_initialized = false;
  bool enabled = false;
  std::string last_artwork_url;
};

struct FlutterWindow::TaskbarState {
  Microsoft::WRL::ComPtr<ITaskbarList3> list;
  HWND hwnd = nullptr;
  HICON icon_prev = nullptr;
  HICON icon_play = nullptr;
  HICON icon_pause = nullptr;
  HICON icon_next = nullptr;
  bool own_prev = false;
  bool own_play = false;
  bool own_pause = false;
  bool own_next = false;
  bool buttons_added = false;
};

struct FlutterWindow::TrayState {
  HWND hwnd = nullptr;
  HICON icon = nullptr;
  bool own_icon = false;
  bool visible = false;
};

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  RemoveTrayIcon();
  if (tray_) {
    if (tray_->own_icon && tray_->icon != nullptr) {
      ::DestroyIcon(tray_->icon);
    }
    tray_.reset();
  }
  ShutdownTaskbar();
  ShutdownSmtc();
  CloseChildProcessJob();
}

void FlutterWindow::SetInitialDeepLink(std::string uri) {
  initial_deep_link_ = std::move(uri);
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }
  window_state_saved_ = false;
  taskbar_button_created_msg_ =
      ::RegisterWindowMessageW(L"TaskbarButtonCreated");
  taskbar_recreated_msg_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  EnsureChildProcessJob();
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
        } else if (method == "updateMediaPositionState") {
          const bool updated = UpdateSmtcTimeline(call.arguments());
          result->Success(flutter::EncodableValue(updated));
        } else if (method == "setMinimizeToTray") {
          SetMinimizeToTray(ExtractBoolArg(call.arguments(), "enabled", false));
          result->Success(flutter::EncodableValue(minimize_to_tray_));
        } else if (method == "attachChildProcessToJob") {
          const auto pid = ExtractPidArg(call.arguments(), "pid");
          const bool attached =
              pid.has_value() ? AttachChildProcessToJob(*pid) : false;
          result->Success(flutter::EncodableValue(attached));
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

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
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

void FlutterWindow::RestoreAndFocusWindow() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  RemoveTrayIcon();
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else if (!::IsWindowVisible(hwnd)) {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::SetForegroundWindow(hwnd);
}

void FlutterWindow::SetMinimizeToTray(bool enabled) {
  minimize_to_tray_ = enabled;
  if (!enabled && tray_ && tray_->visible) {
    RestoreFromTray();
  }
}

bool FlutterWindow::MinimizeToTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  was_maximized_before_tray_ = (::IsZoomed(hwnd) != FALSE);
  if (!AddTrayIcon()) {
    return false;
  }
  ::ShowWindow(hwnd, SW_HIDE);
  return true;
}

bool FlutterWindow::AddTrayIcon() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return false;
  }
  if (!tray_) {
    tray_ = std::make_unique<TrayState>();
  }
  if (tray_->visible) {
    return true;
  }
  if (tray_->icon == nullptr) {
    HINSTANCE instance = ::GetModuleHandleW(nullptr);
    HICON small_icon = static_cast<HICON>(::LoadImageW(
        instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
        GetSystemMetricsForWindowDpi(SM_CXSMICON, hwnd),
        GetSystemMetricsForWindowDpi(SM_CYSMICON, hwnd), LR_DEFAULTCOLOR));
    if (small_icon != nullptr) {
      tray_->icon = small_icon;
      tray_->own_icon = true;
    } else {
      tray_->icon = ::LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
      tray_->own_icon = false;
    }
  }

  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayIconCallbackMessage;
  nid.hIcon = tray_->icon;
  wcscpy_s(nid.szTip, kTrayTooltip);
  if (!::Shell_NotifyIconW(NIM_ADD, &nid)) {
    return false;
  }
  tray_->hwnd = hwnd;
  tray_->visible = true;
  return true;
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_ || !tray_->visible) {
    return;
  }
  if (tray_->hwnd != nullptr) {
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(NOTIFYICONDATAW);
    nid.hWnd = tray_->hwnd;
    nid.uID = kTrayIconId;
    ::Shell_NotifyIconW(NIM_DELETE, &nid);
  }
  tray_->visible = false;
  tray_->hwnd = nullptr;
}

void FlutterWindow::RestoreFromTray() {
  RestoreAndFocusWindow();
}

void FlutterWindow::ShowTrayContextMenu() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  ::AppendMenuW(menu, MF_STRING, kTrayMenuOpenId, kTrayMenuOpenLabel);
  ::AppendMenuW(menu, MF_STRING, kTrayMenuPlayPauseId,
                kTrayMenuPlayPauseLabel);
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kTrayMenuExitId, kTrayMenuExitLabel);
  ::SetMenuDefaultItem(menu, kTrayMenuOpenId, FALSE);

  POINT cursor{};
  ::GetCursorPos(&cursor);
  ::SetForegroundWindow(hwnd);
  const UINT selected = static_cast<UINT>(::TrackPopupMenu(
      menu, TPM_RIGHTBUTTON | TPM_NONOTIFY | TPM_RETURNCMD | TPM_BOTTOMALIGN,
      cursor.x, cursor.y, 0, hwnd, nullptr));
  ::PostMessageW(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);

  switch (selected) {
    case kTrayMenuOpenId:
      RestoreFromTray();
      break;
    case kTrayMenuPlayPauseId:
      EmitMediaCommand("togglePlayPause");
      break;
    case kTrayMenuExitId:
      ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
      break;
    default:
      break;
  }
}

void FlutterWindow::InitializeTaskbar() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  ShutdownTaskbar();

  auto state = std::make_unique<TaskbarState>();
  HRESULT hr = ::CoCreateInstance(CLSID_TaskbarList, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&state->list));
  if (FAILED(hr) || !state->list || FAILED(state->list->HrInit())) {
    return;
  }
  state->hwnd = hwnd;

  const bool light_taskbar = IsSystemTaskbarLightTheme();
  HINSTANCE instance = ::GetModuleHandleW(nullptr);
  HICON fallback_icon = ::LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));

  auto load_glyph = [light_taskbar, fallback_icon, hwnd](MediaGlyph glyph,
                                                         bool* owned) -> HICON {
    HICON created = CreateMediaGlyphIcon(glyph, light_taskbar, hwnd);
    if (created != nullptr) {
      *owned = true;
      return created;
    }
    *owned = false;
    return fallback_icon;
  };

  state->icon_prev = load_glyph(MediaGlyph::kPrevious, &state->own_prev);
  state->icon_play = load_glyph(MediaGlyph::kPlay, &state->own_play);
  state->icon_pause = load_glyph(MediaGlyph::kPause, &state->own_pause);
  state->icon_next = load_glyph(MediaGlyph::kNext, &state->own_next);

  THUMBBUTTON buttons[3]{};
  buttons[0].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[0].iId = kThumbBtnPrevId;
  buttons[0].hIcon = state->icon_prev;
  wcscpy_s(buttons[0].szTip, kThumbPrevTip);
  buttons[0].dwFlags =
      (has_media_metadata_ && can_go_previous_) ? THBF_ENABLED : THBF_DISABLED;

  buttons[1].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[1].iId = kThumbBtnPlayPauseId;
  buttons[1].hIcon = is_media_playing_ ? state->icon_pause : state->icon_play;
  wcscpy_s(buttons[1].szTip, kThumbPlayPauseTip);
  buttons[1].dwFlags = has_media_metadata_ ? THBF_ENABLED : THBF_DISABLED;

  buttons[2].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[2].iId = kThumbBtnNextId;
  buttons[2].hIcon = state->icon_next;
  wcscpy_s(buttons[2].szTip, kThumbNextTip);
  buttons[2].dwFlags =
      (has_media_metadata_ && can_go_next_) ? THBF_ENABLED : THBF_DISABLED;

  if (SUCCEEDED(state->list->ThumbBarAddButtons(hwnd, 3, buttons))) {
    state->buttons_added = true;
  }

  taskbar_ = std::move(state);
  if (last_duration_ms_ > 0) {
    UpdateTaskbarProgress(last_position_ms_, last_duration_ms_,
                          is_media_playing_);
  }
}

void FlutterWindow::ShutdownTaskbar() {
  if (!taskbar_) {
    return;
  }
  if (taskbar_->list && taskbar_->hwnd != nullptr &&
      ::IsWindow(taskbar_->hwnd)) {
    taskbar_->list->SetProgressState(taskbar_->hwnd, TBPF_NOPROGRESS);
  }
  taskbar_->list.Reset();
  if (taskbar_->own_prev && taskbar_->icon_prev != nullptr) {
    ::DestroyIcon(taskbar_->icon_prev);
  }
  if (taskbar_->own_play && taskbar_->icon_play != nullptr) {
    ::DestroyIcon(taskbar_->icon_play);
  }
  if (taskbar_->own_pause && taskbar_->icon_pause != nullptr) {
    ::DestroyIcon(taskbar_->icon_pause);
  }
  if (taskbar_->own_next && taskbar_->icon_next != nullptr) {
    ::DestroyIcon(taskbar_->icon_next);
  }
  taskbar_.reset();
}

void FlutterWindow::RefreshTaskbarIcons() {
  HWND hwnd = GetHandle();
  if (!hwnd || !taskbar_ || !taskbar_->list || !taskbar_->buttons_added) {
    return;
  }
  if (taskbar_->own_prev && taskbar_->icon_prev != nullptr) {
    ::DestroyIcon(taskbar_->icon_prev);
  }
  if (taskbar_->own_play && taskbar_->icon_play != nullptr) {
    ::DestroyIcon(taskbar_->icon_play);
  }
  if (taskbar_->own_pause && taskbar_->icon_pause != nullptr) {
    ::DestroyIcon(taskbar_->icon_pause);
  }
  if (taskbar_->own_next && taskbar_->icon_next != nullptr) {
    ::DestroyIcon(taskbar_->icon_next);
  }

  const bool light_taskbar = IsSystemTaskbarLightTheme();
  HINSTANCE instance = ::GetModuleHandleW(nullptr);
  HICON fallback_icon = ::LoadIconW(instance, MAKEINTRESOURCEW(IDI_APP_ICON));
  auto load_glyph = [light_taskbar, fallback_icon, hwnd](MediaGlyph glyph,
                                                         bool* owned) -> HICON {
    HICON created = CreateMediaGlyphIcon(glyph, light_taskbar, hwnd);
    if (created != nullptr) {
      *owned = true;
      return created;
    }
    *owned = false;
    return fallback_icon;
  };

  taskbar_->icon_prev = load_glyph(MediaGlyph::kPrevious, &taskbar_->own_prev);
  taskbar_->icon_play = load_glyph(MediaGlyph::kPlay, &taskbar_->own_play);
  taskbar_->icon_pause = load_glyph(MediaGlyph::kPause, &taskbar_->own_pause);
  taskbar_->icon_next = load_glyph(MediaGlyph::kNext, &taskbar_->own_next);
  UpdateTaskbarButtons();
}

void FlutterWindow::UpdateTaskbarButtons() {
  HWND hwnd = GetHandle();
  if (!hwnd || !taskbar_ || !taskbar_->list || !taskbar_->buttons_added) {
    return;
  }
  THUMBBUTTON buttons[3]{};
  buttons[0].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[0].iId = kThumbBtnPrevId;
  buttons[0].hIcon = taskbar_->icon_prev;
  wcscpy_s(buttons[0].szTip, kThumbPrevTip);
  buttons[0].dwFlags =
      (has_media_metadata_ && can_go_previous_) ? THBF_ENABLED : THBF_DISABLED;

  buttons[1].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[1].iId = kThumbBtnPlayPauseId;
  buttons[1].hIcon =
      is_media_playing_ ? taskbar_->icon_pause : taskbar_->icon_play;
  wcscpy_s(buttons[1].szTip, kThumbPlayPauseTip);
  buttons[1].dwFlags = has_media_metadata_ ? THBF_ENABLED : THBF_DISABLED;

  buttons[2].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
  buttons[2].iId = kThumbBtnNextId;
  buttons[2].hIcon = taskbar_->icon_next;
  wcscpy_s(buttons[2].szTip, kThumbNextTip);
  buttons[2].dwFlags =
      (has_media_metadata_ && can_go_next_) ? THBF_ENABLED : THBF_DISABLED;

  taskbar_->list->ThumbBarUpdateButtons(hwnd, 3, buttons);
}

void FlutterWindow::UpdateTaskbarProgress(uint64_t position_ms,
                                          uint64_t duration_ms,
                                          bool is_playing) {
  HWND hwnd = GetHandle();
  if (!hwnd || !taskbar_ || !taskbar_->list) {
    return;
  }
  if (duration_ms == 0) {
    taskbar_->list->SetProgressState(hwnd, TBPF_NOPROGRESS);
    return;
  }
  const ULONGLONG clamped_pos = std::min<ULONGLONG>(position_ms, duration_ms);
  taskbar_->list->SetProgressState(hwnd,
                                   is_playing ? TBPF_NORMAL : TBPF_PAUSED);
  taskbar_->list->SetProgressValue(hwnd, clamped_pos, duration_ms);
}

void FlutterWindow::ClearTaskbarProgress() {
  last_position_ms_ = 0;
  last_duration_ms_ = 0;
  HWND hwnd = GetHandle();
  if (hwnd && taskbar_ && taskbar_->list) {
    taskbar_->list->SetProgressState(hwnd, TBPF_NOPROGRESS);
  }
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

  state->artwork_ctx = std::make_shared<SmtcArtworkContext>();
  state->artwork_ctx->hwnd = hwnd;

  state->controls->get_DisplayUpdater(&state->display_updater);
  state->controls->put_IsEnabled(FALSE);
  state->controls->put_IsPlayEnabled(TRUE);
  state->controls->put_IsPauseEnabled(TRUE);
  state->controls->put_IsStopEnabled(TRUE);
  state->controls->put_IsFastForwardEnabled(TRUE);
  state->controls->put_IsRewindEnabled(TRUE);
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

  if (SUCCEEDED(state->controls.As(&state->controls2)) && state->controls2) {
    auto seek_callback = Microsoft::WRL::Callback<SmtcPositionChangeHandler>(
        [hwnd](
            ABI::Windows::Media::ISystemMediaTransportControls* /*sender*/,
            ABI::Windows::Media::IPlaybackPositionChangeRequestedEventArgs*
                args) -> HRESULT {
          if (args == nullptr) {
            return S_OK;
          }
          ABI::Windows::Foundation::TimeSpan requested{};
          if (SUCCEEDED(args->get_RequestedPlaybackPosition(&requested))) {
            const int64_t clamped_ticks = std::max<int64_t>(0, requested.Duration);
            const int64_t requested_ms = std::min<int64_t>(
                clamped_ticks / kTicksPerMillisecond,
                static_cast<int64_t>(std::numeric_limits<uint32_t>::max()));
            ::PostMessageW(hwnd, kSmtcSeekRequestedMessage,
                           static_cast<WPARAM>(requested_ms), 0);
          }
          return S_OK;
        });
    if (seek_callback) {
      if (SUCCEEDED(state->controls2->add_PlaybackPositionChangeRequested(
              seek_callback.Get(), &state->position_change_token))) {
        state->position_change_registered = true;
      }
    }
  }

  smtc_ = std::move(state);
  return true;
}

void FlutterWindow::ShutdownSmtc() {
  if (!smtc_) {
    return;
  }
  if (smtc_->artwork_ctx) {
    auto ctx = smtc_->artwork_ctx;
    ctx->alive.store(false);
    ctx->generation.fetch_add(1);
    {
      std::lock_guard<std::mutex> lock(ctx->mutex);
      ctx->hwnd = nullptr;
      ctx->ready_thumbnail.Reset();
    }
    AbortActiveArtworkHttp(ctx);
    ctx->cv.notify_one();
  }
  if (smtc_->artwork_thread.joinable()) {
    smtc_->artwork_thread.join();
  }
  smtc_->artwork_ctx.reset();
  if (smtc_->controls2 && smtc_->position_change_registered) {
    smtc_->controls2->remove_PlaybackPositionChangeRequested(
        smtc_->position_change_token);
    smtc_->position_change_registered = false;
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
  smtc_->controls2.Reset();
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
  const std::string title = ExtractStringArg(arguments, "title");
  const bool is_title_blank =
      title.find_first_not_of(" \t\r\n") == std::string::npos;
  if (is_title_blank) {
    has_media_metadata_ = false;
    is_media_playing_ = false;
    can_go_next_ = false;
    can_go_previous_ = false;
    if (smtc_) {
      smtc_->enabled = false;
      smtc_->last_artwork_url.clear();
      if (smtc_->artwork_ctx) {
        smtc_->artwork_ctx->generation.fetch_add(1);
        {
          std::lock_guard<std::mutex> lock(smtc_->artwork_ctx->mutex);
          smtc_->artwork_ctx->ready_thumbnail.Reset();
        }
        AbortActiveArtworkHttp(smtc_->artwork_ctx);
      }
      if (smtc_->controls) {
        smtc_->controls->put_PlaybackStatus(
            ABI::Windows::Media::MediaPlaybackStatus_Closed);
        smtc_->controls->put_IsEnabled(FALSE);
      }
      if (smtc_->display_updater) {
        smtc_->display_updater->ClearAll();
        smtc_->display_updater->Update();
      }
    }
    ClearTaskbarProgress();
    UpdateTaskbarButtons();
    return true;
  }

  if (!InitializeSmtc() || !smtc_ || !smtc_->controls) {
    return false;
  }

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

  has_media_metadata_ = true;
  is_media_playing_ = is_playing;
  can_go_next_ = can_go_next;
  can_go_previous_ = can_go_previous;

  smtc_->enabled = true;
  smtc_->controls->put_IsEnabled(TRUE);
  smtc_->controls->put_IsPlayEnabled(TRUE);
  smtc_->controls->put_IsPauseEnabled(TRUE);
  smtc_->controls->put_IsStopEnabled(TRUE);
  smtc_->controls->put_IsFastForwardEnabled(TRUE);
  smtc_->controls->put_IsRewindEnabled(TRUE);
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
      smtc_->display_updater->put_Thumbnail(nullptr);
      if (StartsWithHttpScheme(artwork_url)) {
        QueueSmtcArtworkDownload(artwork_url);
      } else if (smtc_->artwork_ctx) {
        smtc_->artwork_ctx->generation.fetch_add(1);
      }
    }

    smtc_->display_updater->Update();
  }

  UpdateTaskbarButtons();
  if (last_duration_ms_ > 0) {
    UpdateTaskbarProgress(last_position_ms_, last_duration_ms_,
                          is_media_playing_);
  }
  return true;
}

void FlutterWindow::UpdateSmtcPlaybackState(bool is_playing) {
  is_media_playing_ = is_playing;
  if (smtc_ && smtc_->controls && smtc_->enabled) {
    smtc_->controls->put_PlaybackStatus(
        is_playing ? ABI::Windows::Media::MediaPlaybackStatus_Playing
                   : ABI::Windows::Media::MediaPlaybackStatus_Paused);
  }
  UpdateTaskbarButtons();
  if (last_duration_ms_ > 0) {
    UpdateTaskbarProgress(last_position_ms_, last_duration_ms_,
                          is_media_playing_);
  }
}

bool FlutterWindow::UpdateSmtcTimeline(
    const flutter::EncodableValue* arguments) {
  if (!has_media_metadata_) {
    ClearTaskbarProgress();
    return false;
  }
  const double duration_sec = ExtractDoubleArg(arguments, "durationSeconds", 0.0);
  const double position_sec = ExtractDoubleArg(arguments, "positionSeconds", 0.0);
  const double playback_rate = ExtractDoubleArg(arguments, "playbackRate", 1.0);

  if (!(duration_sec > 0.0) || !std::isfinite(duration_sec)) {
    ClearTaskbarProgress();
    if (smtc_ && smtc_->controls2) {
      Microsoft::WRL::ComPtr<IInspectable> inspectable;
      Microsoft::WRL::ComPtr<
          ABI::Windows::Media::ISystemMediaTransportControlsTimelineProperties>
          timeline;
      Microsoft::WRL::Wrappers::HStringReference timeline_class_id(
          RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties);
      if (SUCCEEDED(::RoActivateInstance(timeline_class_id.Get(),
                                         &inspectable)) &&
          inspectable && SUCCEEDED(inspectable.As(&timeline)) && timeline) {
        const ABI::Windows::Foundation::TimeSpan zero{0};
        timeline->put_StartTime(zero);
        timeline->put_EndTime(zero);
        timeline->put_MinSeekTime(zero);
        timeline->put_MaxSeekTime(zero);
        timeline->put_Position(zero);
        smtc_->controls2->UpdateTimelineProperties(timeline.Get());
      }
    }
    return true;
  }

  const double clamped_pos_sec =
      std::clamp(std::isfinite(position_sec) ? position_sec : 0.0, 0.0,
                 duration_sec);
  last_duration_ms_ = std::max<uint64_t>(
      1u, static_cast<uint64_t>(std::llround(duration_sec * 1000.0)));
  last_position_ms_ = std::min<uint64_t>(
      last_duration_ms_,
      static_cast<uint64_t>(std::llround(clamped_pos_sec * 1000.0)));

  const bool effective_playing = has_media_metadata_
                                     ? (is_media_playing_ && playback_rate > 0.0)
                                     : (playback_rate > 0.0);
  UpdateTaskbarProgress(last_position_ms_, last_duration_ms_,
                        effective_playing);

  if (!InitializeSmtc() || !smtc_ || !smtc_->controls2) {
    return false;
  }

  Microsoft::WRL::ComPtr<IInspectable> inspectable;
  Microsoft::WRL::ComPtr<
      ABI::Windows::Media::ISystemMediaTransportControlsTimelineProperties>
      timeline;
  Microsoft::WRL::Wrappers::HStringReference timeline_class_id(
      RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties);
  if (FAILED(::RoActivateInstance(timeline_class_id.Get(), &inspectable)) ||
      !inspectable || FAILED(inspectable.As(&timeline)) || !timeline) {
    return false;
  }

  const int64_t duration_ticks =
      static_cast<int64_t>(std::llround(duration_sec * static_cast<double>(kTicksPerSecond)));
  const int64_t position_ticks = std::clamp<int64_t>(
      static_cast<int64_t>(std::llround(clamped_pos_sec * static_cast<double>(kTicksPerSecond))),
      0, duration_ticks);

  timeline->put_StartTime(ABI::Windows::Foundation::TimeSpan{0});
  timeline->put_EndTime(ABI::Windows::Foundation::TimeSpan{duration_ticks});
  timeline->put_MinSeekTime(ABI::Windows::Foundation::TimeSpan{0});
  timeline->put_MaxSeekTime(ABI::Windows::Foundation::TimeSpan{duration_ticks});
  timeline->put_Position(ABI::Windows::Foundation::TimeSpan{position_ticks});

  const HRESULT hr = smtc_->controls2->UpdateTimelineProperties(timeline.Get());
  if (std::isfinite(playback_rate) && playback_rate > 0.0) {
    smtc_->controls2->put_PlaybackRate(playback_rate);
  }
  return SUCCEEDED(hr);
}

void FlutterWindow::QueueSmtcArtworkDownload(const std::string& artwork_url) {
  if (!smtc_ || !smtc_->artwork_ctx) {
    return;
  }
  auto ctx = smtc_->artwork_ctx;
  const uint32_t next_gen = ctx->generation.fetch_add(1) + 1;
  AbortActiveArtworkHttp(ctx);
  {
    std::lock_guard<std::mutex> lock(ctx->mutex);
    ctx->pending_url = artwork_url;
    ctx->pending_generation = next_gen;
  }
  if (!smtc_->artwork_thread.joinable()) {
    smtc_->artwork_thread = std::thread([ctx]() {
      const HRESULT ro_hr = ::RoInitialize(RO_INIT_MULTITHREADED);
      const bool ro_initialized = SUCCEEDED(ro_hr);
      uint32_t processed_gen = 0;
      while (true) {
        std::string job_url;
        uint32_t job_gen = 0;
        {
          std::unique_lock<std::mutex> lock(ctx->mutex);
          ctx->cv.wait(lock, [&ctx, processed_gen]() {
            return !ctx->alive.load() ||
                   ctx->pending_generation != processed_gen;
          });
          if (!ctx->alive.load()) {
            break;
          }
          job_url = ctx->pending_url;
          job_gen = ctx->pending_generation;
        }
        processed_gen = job_gen;
        if (job_url.empty()) {
          continue;
        }
        std::vector<uint8_t> image_bytes;
        Microsoft::WRL::AgileRef agile_ref;
        if (DownloadArtworkToMemory(job_url, job_gen, ctx, &image_bytes) &&
            ctx->alive.load() && ctx->generation.load() == job_gen) {
          CreateThumbnailFromMemoryBytes(image_bytes, &agile_ref);
        }
        if (!ctx->alive.load() || ctx->generation.load() != job_gen) {
          continue;
        }
        HWND target_hwnd = nullptr;
        {
          std::lock_guard<std::mutex> lock(ctx->mutex);
          if (ctx->alive.load() && ctx->generation.load() == job_gen &&
              ctx->hwnd != nullptr) {
            ctx->ready_thumbnail = std::move(agile_ref);
            ctx->ready_thumbnail_fallback_url = std::move(job_url);
            ctx->ready_thumbnail_generation = job_gen;
            target_hwnd = ctx->hwnd;
          }
        }
        if (target_hwnd != nullptr) {
          ::PostMessageW(target_hwnd, kSmtcThumbnailReadyMessage,
                         static_cast<WPARAM>(job_gen), 0);
        }
      }
      if (ro_initialized) {
        ::RoUninitialize();
      }
    });
  }
  ctx->cv.notify_one();
}

void FlutterWindow::ApplySmtcThumbnailFromUri(const std::string& url) {
  if (!smtc_ || !smtc_->display_updater || !smtc_->enabled ||
      !StartsWithHttpScheme(url)) {
    return;
  }
  const std::wstring wide_url = Utf8ToWide(url);
  Microsoft::WRL::Wrappers::HString url_hs;
  Microsoft::WRL::ComPtr<ABI::Windows::Foundation::IUriRuntimeClassFactory>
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
      SUCCEEDED(
          ::RoGetActivationFactory(uri_class_id.Get(),
                                   IID_PPV_ARGS(&uri_factory))) &&
      uri_factory && SUCCEEDED(uri_factory->CreateUri(url_hs.Get(), &uri)) &&
      uri &&
      SUCCEEDED(::RoGetActivationFactory(stream_class_id.Get(),
                                         IID_PPV_ARGS(&stream_statics))) &&
      stream_statics &&
      SUCCEEDED(stream_statics->CreateFromUri(uri.Get(), &thumbnail_ref)) &&
      thumbnail_ref) {
    smtc_->display_updater->put_Thumbnail(thumbnail_ref.Get());
    smtc_->display_updater->Update();
  }
}

void FlutterWindow::HandleSmtcThumbnailReady(uint32_t generation) {
  if (!smtc_ || !smtc_->artwork_ctx || !smtc_->enabled ||
      !smtc_->display_updater) {
    return;
  }
  auto ctx = smtc_->artwork_ctx;
  if (ctx->generation.load() != generation) {
    return;
  }
  Microsoft::WRL::AgileRef agile_ref;
  std::string fallback_url;
  {
    std::lock_guard<std::mutex> lock(ctx->mutex);
    if (ctx->ready_thumbnail_generation != generation) {
      return;
    }
    agile_ref = std::move(ctx->ready_thumbnail);
    fallback_url = std::move(ctx->ready_thumbnail_fallback_url);
  }
  if (agile_ref) {
    Microsoft::WRL::ComPtr<
        ABI::Windows::Storage::Streams::IRandomAccessStreamReference>
        thumbnail_ref;
    if (SUCCEEDED(agile_ref.As(&thumbnail_ref)) && thumbnail_ref) {
      smtc_->display_updater->put_Thumbnail(thumbnail_ref.Get());
      smtc_->display_updater->Update();
      return;
    }
  }
  if (IsPublicHttpsUrl(fallback_url) &&
      fallback_url == smtc_->last_artwork_url) {
    ApplySmtcThumbnailFromUri(fallback_url);
  }
}

bool FlutterWindow::EnsureChildProcessJob() {
  if (child_process_job_ != nullptr) {
    return true;
  }
  HANDLE job = ::CreateJobObjectW(nullptr, nullptr);
  if (job == nullptr) {
    return false;
  }
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION info{};
  info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
  if (!::SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info,
                                 sizeof(info))) {
    ::CloseHandle(job);
    return false;
  }
  child_process_job_ = job;
  return true;
}

void FlutterWindow::CloseChildProcessJob() {
  if (child_process_job_ != nullptr) {
    ::CloseHandle(child_process_job_);
    child_process_job_ = nullptr;
  }
}

bool FlutterWindow::AttachChildProcessToJob(DWORD pid) {
  if (pid == 0 || pid == ::GetCurrentProcessId()) {
    return false;
  }
  if (!EnsureChildProcessJob()) {
    return false;
  }
  HANDLE process =
      ::OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE, FALSE, pid);
  if (process == nullptr) {
    return false;
  }
  const BOOL assigned = ::AssignProcessToJobObject(child_process_job_, process);
  ::CloseHandle(process);
  return assigned != FALSE;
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

  int primary_work_offset_x = 0;
  int primary_work_offset_y = 0;
  HMONITOR primary_monitor =
      ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO primary_mi{sizeof(MONITORINFO)};
  if (primary_monitor != nullptr &&
      ::GetMonitorInfoW(primary_monitor, &primary_mi)) {
    primary_work_offset_x = primary_mi.rcWork.left - primary_mi.rcMonitor.left;
    primary_work_offset_y = primary_mi.rcWork.top - primary_mi.rcMonitor.top;
  }

  RECT screen_rect{x + primary_work_offset_x, y + primary_work_offset_y,
                   x + primary_work_offset_x + width,
                   y + primary_work_offset_y + height};
  HMONITOR monitor = ::MonitorFromRect(&screen_rect, MONITOR_DEFAULTTONEAREST);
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

  const int ws_left = mi.rcWork.left - primary_work_offset_x;
  const int ws_top = mi.rcWork.top - primary_work_offset_y;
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
      (tray_ && tray_->visible)
          ? was_maximized_before_tray_
          : ((placement.showCmd == SW_SHOWMAXIMIZED) ||
             ((placement.flags & WPF_RESTORETOMAXIMIZED) != 0));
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
  RemoveTrayIcon();
  ClearTaskbarProgress();
  Win32Window::OnClose();
}

void FlutterWindow::OnDestroy() {
  if (!window_state_saved_) {
    SaveWindowState();
  }
  RemoveTrayIcon();
  if (tray_) {
    if (tray_->own_icon && tray_->icon != nullptr) {
      ::DestroyIcon(tray_->icon);
    }
    tray_.reset();
  }
  ShutdownTaskbar();
  ShutdownSmtc();
  CloseChildProcessJob();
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

  if (taskbar_button_created_msg_ != 0 &&
      message == taskbar_button_created_msg_) {
    InitializeTaskbar();
    return 0;
  }
  if (taskbar_recreated_msg_ != 0 && message == taskbar_recreated_msg_) {
    if (tray_ && tray_->visible) {
      tray_->visible = false;
      AddTrayIcon();
    }
    return 0;
  }

  switch (message) {
    case WM_SYSCOMMAND: {
      if (minimize_to_tray_ && (wparam & 0xFFF0) == SC_MINIMIZE) {
        if (MinimizeToTray()) {
          return 0;
        }
      }
      break;
    }
    case WM_COMMAND: {
      if (HIWORD(wparam) == THBN_CLICKED) {
        switch (LOWORD(wparam)) {
          case kThumbBtnPrevId:
            EmitMediaCommand("previous");
            return 0;
          case kThumbBtnPlayPauseId:
            EmitMediaCommand("togglePlayPause");
            return 0;
          case kThumbBtnNextId:
            EmitMediaCommand("next");
            return 0;
          default:
            break;
        }
      }
      break;
    }
    case kTrayIconCallbackMessage: {
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        RestoreFromTray();
        return 0;
      }
      if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
        return 0;
      }
      return 0;
    }
    case kSmtcSeekRequestedMessage: {
      const double seconds = static_cast<double>(wparam) / 1000.0;
      const long long whole_seconds =
          std::max<long long>(0, std::llround(seconds));
      const std::string seek_cmd = "seek:" + std::to_string(whole_seconds);
      EmitMediaCommand(seek_cmd.c_str());
      return 0;
    }
    case kSmtcThumbnailReadyMessage: {
      HandleSmtcThumbnailReady(static_cast<uint32_t>(wparam));
      return 0;
    }
    case WM_SETTINGCHANGE: {
      if (lparam != 0 &&
          ::_wcsicmp(reinterpret_cast<const wchar_t*>(lparam),
                     L"ImmersiveColorSet") == 0) {
        RefreshTaskbarIcons();
      }
      break;
    }
    case WM_DPICHANGED: {
      RefreshTaskbarIcons();
      break;
    }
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
      if (smtc_ && smtc_->enabled) {
        break;
      }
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
          RestoreAndFocusWindow();
          if (deep_link_channel_) {
            deep_link_channel_->InvokeMethod(
                "onDeepLink", std::make_unique<flutter::EncodableValue>(uri));
          } else {
            initial_deep_link_ = std::move(uri);
          }
          return TRUE;
        }
        if (cds->dwData == kActivateCopyDataId) {
          RestoreAndFocusWindow();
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
