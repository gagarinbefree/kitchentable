// Local test in an x64 Developer Command Prompt. Use a scratch directory,
// set RUNNER to client\windows\runner and ENGINE to the Flutter SDK's
// bin\cache\artifacts\engine\windows-x64 directory.
// set PATH=%ENGINE%;%PATH%
// cl /std:c++17 /EHsc /utf-8 /DUNICODE /D_UNICODE /I"%RUNNER%" /I"%ENGINE%" ^
//   "%RUNNER%\..\..\test\windows\WindowPlacementTests.cpp" "%RUNNER%\win32_window.cpp" ^
//   "%RUNNER%\tray.cpp" "%ENGINE%\flutter_windows.dll.lib" user32.lib shell32.lib ^
//   advapi32.lib dwmapi.lib gdi32.lib /link /manifest:embed /manifestinput:"%RUNNER%\runner.exe.manifest"
#include "win32_window.h"
#include "tray.h"

#include <process.h>

#include <cstdio>
#include <stdexcept>
#include <string>

namespace {
#define CHECK(condition) \
  do { if (!(condition)) throw std::runtime_error(#condition); } while (false)

// Redirect HKCU so this test cannot replace the user's window settings.
class TestProfile {
 public:
  explicit TestProfile(DWORD owner) : owner_(owner == GetCurrentProcessId()) {
    swprintf_s(path_, L"Software\\KitchenTableWindowTest-%lu", owner);
    if (owner_) {
      DWORD disposition = 0;
      CHECK(RegCreateKeyExW(HKEY_CURRENT_USER, path_, 0, nullptr, 0,
                            KEY_ALL_ACCESS, nullptr, &key_, &disposition) == ERROR_SUCCESS);
      CHECK(disposition == REG_CREATED_NEW_KEY);
    } else {
      CHECK(RegOpenKeyExW(HKEY_CURRENT_USER, path_, 0, KEY_ALL_ACCESS, &key_) ==
            ERROR_SUCCESS);
    }
    CHECK(RegOverridePredefKey(HKEY_CURRENT_USER, key_) == ERROR_SUCCESS);
  }
  ~TestProfile() {
    RegOverridePredefKey(HKEY_CURRENT_USER, nullptr);
    RegCloseKey(key_);
    if (owner_) RegDeleteTreeW(HKEY_CURRENT_USER, path_);
  }

 private:
  bool owner_;
  wchar_t path_[100]{};
  HKEY key_ = nullptr;
};

class TestWindow : public Win32Window {
 public:
  TestWindow() {
    CHECK(Create(L"Window placement test", {10, 10}, {320, 320}));
    StartTray(GetHandle());
    CHECK(!IsWindowVisible(GetHandle()));
    Show();
    CHECK(IsWindowVisible(GetHandle()) && !IsIconic(GetHandle()));
  }

  RECT Bounds() {
    RECT rect{};
    CHECK(GetWindowRect(GetHandle(), &rect));
    return rect;
  }

  void Exit() {
    CHECK(ExitFromTray(GetHandle()));
    MSG msg{};
    while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      DispatchMessageW(&msg);
    }
    CHECK(!GetHandle());
  }

 protected:
  LRESULT MessageHandler(HWND hwnd, UINT msg, WPARAM w, LPARAM l) noexcept override {
    if (HandleTray(msg, w, l)) return 0;
    if (msg == WM_DESTROY) StopTray();
    return Win32Window::MessageHandler(hwnd, msg, w, l);
  }
};
}  // namespace

int wmain(int argc, wchar_t** argv) try {
  if (argc == 2) {
    TestProfile profile(std::stoul(argv[1]));
    TestWindow window;
    RECT expected{85, 67, 85 + 497, 67 + 453};
    RECT actual = window.Bounds();
    CHECK(EqualRect(&expected, &actual));
    window.Exit();
    return 0;
  }
  const DWORD pid = GetCurrentProcessId();
  TestProfile profile(pid);
  RECT expected{};
  {
    TestWindow window;
    MoveWindow(window.GetHandle(), 85, 67, 497, 453, TRUE);
    SendMessageW(window.GetHandle(), WM_CLOSE, 0, 0);
    CHECK(!IsWindowVisible(window.GetHandle()));
    window.Exit();
  }
  // Relaunch in a fresh process, with the same isolated registry profile.
  CHECK(_wspawnl(_P_WAIT, argv[0], L"WindowPlacementTests",
                 std::to_wstring(pid).c_str(), nullptr) == 0);
  {
    TestWindow window;
    MoveWindow(window.GetHandle(), 54, 91, 522, 471, TRUE);
    expected = window.Bounds();
    ShowWindow(window.GetHandle(), SW_MAXIMIZE);
    window.Exit();
  }
  {
    TestWindow window;
    CHECK(IsZoomed(window.GetHandle()));
    ShowWindow(window.GetHandle(), SW_MINIMIZE);
    window.Exit();
  }
  {
    TestWindow window;
    CHECK(IsZoomed(window.GetHandle()));
    ShowWindow(window.GetHandle(), SW_RESTORE);
    RECT actual = window.Bounds();
    CHECK(EqualRect(&expected, &actual));
    ShowWindow(window.GetHandle(), SW_MINIMIZE);
    window.Exit();
  }
  {
    TestWindow window;
    RECT actual = window.Bounds();
    CHECK(EqualRect(&expected, &actual));
    window.Exit();
  }
  puts("Window placement and tray exit passed.");
  return 0;
} catch (const std::exception& error) {
  fprintf(stderr, "Window placement failed: %s\n", error.what());
  return 1;
}
