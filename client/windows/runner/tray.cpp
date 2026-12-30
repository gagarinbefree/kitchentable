#include "tray.h"

#include <shellapi.h>

#include "resource.h"

namespace {
constexpr UINT kCallback = WM_APP + 751;
constexpr UINT kRestore = WM_APP + 752;
constexpr UINT kExit = WM_APP + 753;
constexpr UINT kMinimized = WM_APP + 754;
const UINT taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
NOTIFYICONDATAW icon{};
bool installed = false;
bool english = false;

bool Install() {
  if (installed) return true;
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  if (!Shell_NotifyIconW(NIM_ADD, &icon)) return false;
  icon.uVersion = NOTIFYICON_VERSION_4;
  Shell_NotifyIconW(NIM_SETVERSION, &icon);
  installed = true;
  return true;
}

void Restore() {
  ShowWindow(icon.hWnd, IsIconic(icon.hWnd) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(icon.hWnd);
}

HBITMAP AppMenuBitmap() {
  const auto app_icon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
  if (!app_icon) return nullptr;
  ICONINFO info{};
  const BOOL loaded = GetIconInfo(app_icon, &info);
  DestroyIcon(app_icon);
  if (!loaded) return nullptr;
  DeleteObject(info.hbmMask);
  return info.hbmColor;
}

void SetMenuIcon(HMENU menu, UINT command, HBITMAP bitmap) {
  MENUITEMINFOW item{};
  item.cbSize = sizeof(item);
  item.fMask = MIIM_BITMAP;
  item.hbmpItem = bitmap;
  SetMenuItemInfoW(menu, command, FALSE, &item);
}

void Menu() {
  POINT cursor{};
  GetCursorPos(&cursor);
  const auto menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, 1, english ? L"Open KitchenTable" : L"Открыть KitchenTable");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, 2, english ? L"Exit" : L"Выйти");
  const auto app_bitmap = AppMenuBitmap();
  if (app_bitmap) SetMenuIcon(menu, 1, app_bitmap);
  SetMenuIcon(menu, 2, HBMMENU_POPUP_CLOSE);
  SetMenuDefaultItem(menu, 1, FALSE);
  SetForegroundWindow(icon.hWnd);
  const int selected = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                      cursor.x, cursor.y, 0, icon.hWnd, nullptr);
  DestroyMenu(menu);
  if (app_bitmap) DeleteObject(app_bitmap);
  PostMessageW(icon.hWnd, WM_NULL, 0, 0);
  if (selected == 1) Restore();
  if (selected == 2) ExitFromTray(icon.hWnd);
}
}  // namespace

bool RestoreExistingWindow() {
  HWND window = FindWindowW(kKitchenTableClass, nullptr);
  if (!window) return false;
  DWORD process = 0;
  GetWindowThreadProcessId(window, &process);
  if (process) AllowSetForegroundWindow(process);
  return PostMessageW(window, kRestore, 0, 0) != FALSE;
}

void SetTrayEnglish(bool value) { english = value; }

void StartTray(HWND window) {
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = 1;
  icon.uCallbackMessage = kCallback;
  icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"KitchenTable");
  Install();
}

void StopTray() {
  if (installed) Shell_NotifyIconW(NIM_DELETE, &icon);
  installed = false;
  icon = {};
}

void RestoreFromTray(HWND window) { PostMessageW(window, kRestore, 0, 0); }
bool ExitFromTray(HWND window) { return PostMessageW(window, kExit, 0, 0) != FALSE; }

bool HandleTray(UINT message, WPARAM wparam, LPARAM lparam) {
  if (!icon.hWnd) return false;
  if (taskbar_created && message == taskbar_created) {
    installed = false;
    if (!Install() && !IsWindowVisible(icon.hWnd)) Restore();
    return true;
  }
  switch (message) {
    case WM_CLOSE:
      if (!Install()) return false;
      ShowWindow(icon.hWnd, SW_HIDE);
      return true;
    case WM_SIZE:
      // Let the Flutter engine observe minimization before hiding the window.
      if (wparam == SIZE_MINIMIZED) PostMessageW(icon.hWnd, kMinimized, 0, 0);
      return false;
    case kMinimized:
      if (IsIconic(icon.hWnd) && Install()) ShowWindow(icon.hWnd, SW_HIDE);
      return true;
    case kExit:
      DestroyWindow(icon.hWnd);
      return true;
    case kRestore:
      Restore();
      return true;
    case kCallback:
      switch (LOWORD(lparam)) {
        case NIN_SELECT:
        case NIN_KEYSELECT:
        case WM_LBUTTONUP:
          Restore();
          break;
        case WM_CONTEXTMENU:
        case WM_RBUTTONUP:
          Menu();
          break;
      }
      return true;
    default:
      return false;
  }
}
