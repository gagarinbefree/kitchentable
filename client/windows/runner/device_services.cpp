#include "device_services.h"
#include "tray.h"
#include "ui_watchdog.h"

#include <bcrypt.h>
#include <shlobj.h>
#include <wincred.h>
#include <wrl.h>
#include <WebView2.h>
#include <firebase/app_check.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <chrono>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace {
using namespace firebase::app_check;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Reply = std::function<void(AppCheckToken, int, const std::string&)>;
constexpr wchar_t kCheckPage[] =
    L"https://gagarinbefree.github.io/kitchentable/desktop-check.html";
constexpr UINT kRequest = WM_APP + 732;
constexpr UINT kClose = WM_APP + 733;
constexpr UINT_PTR kTimeout = 0x4b544143;
constexpr DWORD kSeedSize = 32;

// Credentials are local to the signed-in Windows user and never roam.
bool OpenSeed(const std::string& id, std::vector<uint8_t>& seed) {
  if (id.size() != 64 || id.find_first_not_of("0123456789abcdef") !=
                             std::string::npos) return false;
  std::wstring target = L"KitchenTable/key/" + std::wstring(id.begin(), id.end());
  PCREDENTIALW saved = nullptr;
  if (CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &saved)) {
    const bool valid = saved->CredentialBlobSize == kSeedSize;
    if (valid) seed.assign(saved->CredentialBlob, saved->CredentialBlob + kSeedSize);
    SecureZeroMemory(saved->CredentialBlob, saved->CredentialBlobSize);
    CredFree(saved);
    return valid;
  }
  if (GetLastError() != ERROR_NOT_FOUND) return false;
  seed.resize(kSeedSize);
  if (BCryptGenRandom(nullptr, seed.data(), kSeedSize,
                      BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) return false;
  CREDENTIALW item{};
  item.Type = CRED_TYPE_GENERIC;
  item.TargetName = target.data();
  item.Persist = CRED_PERSIST_LOCAL_MACHINE;
  item.CredentialBlobSize = kSeedSize;
  item.CredentialBlob = seed.data();
  return CredWriteW(&item, 0) != FALSE;
}

bool Trusted(LPWSTR source) {
  const bool valid = source && wcscmp(source, kCheckPage) == 0;
  CoTaskMemFree(source);
  return valid;
}

// The Firebase SDK may ask from a worker thread. WebView2 belongs to the
// window thread. Coalesce concurrent requests and discard late callbacks.
class DesktopCheck final : public AppCheckProviderFactory, public AppCheckProvider {
 public:
  AppCheckProvider* CreateProvider(firebase::App*) override { return this; }

  void Start(HWND window) {
    std::lock_guard<std::mutex> lock(mutex_);
    window_ = window;
    AppCheck::SetAppCheckProviderFactory(this);
  }

  void GetToken(Reply reply) override {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (window_ && PostMessageW(window_, kRequest, 0, 0)) {
        pending_.push_back(std::move(reply));
        return;
      }
    }
    reply({}, kAppCheckErrorUnknown, "App Check stopped");
  }

  void Stop() {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      window_ = nullptr;
    }
    Close();
    Complete({});
  }

  void Request() {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (pending_.empty() || running_ || !window_) return;
    }
    if (token_.expire_time_millis > Now() + 60000) {
      Complete(token_);
      return;
    }
    Close();
    running_ = true;
    const auto job = ++generation_;
    SetTimer(window_, kTimeout, 85000, nullptr);
    PWSTR local = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local))) {
      Complete({});
      return;
    }
    const auto folder = std::wstring(local) + L"\\KitchenTable\\AppCheck";
    CoTaskMemFree(local);
    auto created = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
        [this, job](HRESULT hr, ICoreWebView2Environment* environment) -> HRESULT {
          if (!Active(job)) return S_OK;
          if (FAILED(hr) || !environment) {
            Complete({});
            return S_OK;
          }
          auto ready = Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
              [this, job](HRESULT result, ICoreWebView2Controller* controller) -> HRESULT {
                if (!Active(job)) return S_OK;
                if (FAILED(result) || !controller || !Navigate(controller, job)) Complete({});
                return S_OK;
              });
          if (FAILED(environment->CreateCoreWebView2Controller(window_, ready.Get()))) Complete({});
          return S_OK;
        });
    if (FAILED(CreateCoreWebView2EnvironmentWithOptions(nullptr, folder.c_str(), nullptr,
                                                       created.Get()))) Complete({});
  }

  void Close() {
    if (controller_) {
      controller_->Close();
      controller_.Reset();
    }
  }

  void Cleanup() {
    if (!running_) Close();
  }

  void Timeout() {
    if (running_) Complete({});
  }

 private:
  static int64_t Now() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
  }
  bool Active(unsigned job) const { return running_ && generation_ == job; }

  void Complete(AppCheckToken token) {
    if (window_) {
      KillTimer(window_, kTimeout);
      PostMessageW(window_, kClose, 0, 0);
    }
    running_ = false;
    token_ = std::move(token);
    std::vector<Reply> replies;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      pending_.swap(replies);
    }
    for (auto& reply : replies) {
      if (token_.token.empty()) {
        reply({}, kAppCheckErrorUnknown, "Could not verify KitchenTable with WebView2");
      } else {
        reply(token_, 0, "");
      }
    }
  }

  bool Navigate(ICoreWebView2Controller* controller, unsigned job) {
    controller_ = controller;
    controller_->put_IsVisible(FALSE);
    controller_->put_Bounds(RECT{0, 0, 640, 480});
    ComPtr<ICoreWebView2> view;
    if (FAILED(controller_->get_CoreWebView2(&view))) return false;
    ComPtr<ICoreWebView2Settings> settings;
    if (FAILED(view->get_Settings(&settings))) return false;
    settings->put_AreDevToolsEnabled(FALSE);
    settings->put_AreHostObjectsAllowed(FALSE);
    settings->put_AreDefaultContextMenusEnabled(FALSE);
    EventRegistrationToken cookie{};
    auto navigation = Callback<ICoreWebView2NavigationStartingEventHandler>(
        [](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
          LPWSTR uri = nullptr;
          args->get_Uri(&uri);
          if (!Trusted(uri)) args->put_Cancel(TRUE);
          return S_OK;
        });
    auto message = Callback<ICoreWebView2WebMessageReceivedEventHandler>(
        [this, job](ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
          if (!Active(job)) return S_OK;
          LPWSTR source = nullptr;
          args->get_Source(&source);
          if (!Trusted(source)) return S_OK;
          LPWSTR data = nullptr;
          if (FAILED(args->TryGetWebMessageAsString(&data)) || !data) return S_OK;
          std::wstring value(data);
          CoTaskMemFree(data);
          wchar_t* end = nullptr;
          const auto expiry = wcstoll(value.c_str(), &end, 10);
          if (*end != L' ' || expiry <= Now() || value.size() > 8192 ||
              value.find_first_not_of(L"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.",
                                      1 + (end - value.c_str())) != std::wstring::npos) {
            Complete({});
          } else {
            std::string jwt;
            // The alphabet above was restricted to ASCII.
            for (++end; *end; ++end) jwt.push_back(static_cast<char>(*end));
            Complete({jwt, expiry});
          }
          return S_OK;
        });
    return SUCCEEDED(view->add_NavigationStarting(navigation.Get(), &cookie)) &&
           SUCCEEDED(view->add_WebMessageReceived(message.Get(), &cookie)) &&
           SUCCEEDED(view->Navigate(kCheckPage));
  }

  HWND window_ = nullptr;
  std::mutex mutex_;
  std::vector<Reply> pending_;
  bool running_ = false;
  unsigned generation_ = 0;
  AppCheckToken token_{};
  ComPtr<ICoreWebView2Controller> controller_;
};
DesktopCheck check;
UiWatchdog watchdog;
}  // namespace

void StartDeviceServices(HWND window, flutter::BinaryMessenger* messenger) {
  check.Start(window);
  watchdog.Start(window);
  flutter::MethodChannel<> diagnostics(messenger, "kitchentable/diagnostics",
      &flutter::StandardMethodCodec::GetInstance());
  diagnostics.SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "stall") {
      result->Success(flutter::EncodableValue(watchdog.Pending()));
    } else if (call.method_name() == "ack" && call.arguments()) {
      watchdog.Acknowledge(call.arguments()->LongValue());
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
  flutter::MethodChannel<> language(messenger, "kitchentable/language",
                                    &flutter::StandardMethodCodec::GetInstance());
  language.SetMethodCallHandler([](const auto& call, auto result) {
    const auto* code = std::get_if<std::string>(call.arguments());
    if (call.method_name() == "select" && code) {
      SetTrayEnglish(*code == "en");
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
  flutter::MethodChannel<> tray(messenger, "kitchentable/tray",
                               &flutter::StandardMethodCodec::GetInstance());
  tray.SetMethodCallHandler([window](const auto& call, auto result) {
    if (call.method_name() == "restore") {
      RestoreFromTray(window);
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
  flutter::MethodChannel<> updates(messenger, "kitchentable/updates",
                                  &flutter::StandardMethodCodec::GetInstance());
  updates.SetMethodCallHandler([window](const auto& call, auto result) {
    using Value = flutter::EncodableValue;
    if (call.method_name() == "installed") {
      const auto name = std::to_string(FLUTTER_VERSION_MAJOR) + "." +
                        std::to_string(FLUTTER_VERSION_MINOR) + "." +
                        std::to_string(FLUTTER_VERSION_PATCH);
      constexpr int code = (FLUTTER_VERSION_MAJOR == 1 ? 0 : FLUTTER_VERSION_MAJOR * 1000000)
                           + FLUTTER_VERSION_PATCH;
      result->Success(Value(flutter::EncodableMap{
          {Value("name"), Value(name)}, {Value("code"), Value(code)}}));
    } else if (call.method_name() == "close") {
      if (ExitFromTray(window)) result->Success();
      else result->Error("shutdown", "Cannot close KitchenTable");
    } else {
      result->NotImplemented();
    }
  });
  flutter::MethodChannel<> keys(messenger, "kitchentable/messaging-keys",
                                &flutter::StandardMethodCodec::GetInstance());
  keys.SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "open" || !call.arguments()) {
      result->NotImplemented();
      return;
    }
    const auto* id = std::get_if<std::string>(call.arguments());
    std::vector<uint8_t> seed;
    if (!id || !OpenSeed(*id, seed)) {
      result->Error("storage", "Cannot access Windows credentials");
    } else {
      result->Success(flutter::EncodableValue(seed));
    }
    if (!seed.empty()) SecureZeroMemory(seed.data(), seed.size());
  });
}

bool HandleDeviceServices(UINT message, WPARAM parameter) {
  if (message == kRequest) check.Request();
  else if (message == kClose) check.Cleanup();
  else if (message == WM_TIMER && parameter == kTimeout) check.Timeout();
  else return false;
  return true;
}

void StopDeviceServices() {
  watchdog.Stop();
  check.Stop();
}
