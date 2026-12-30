#pragma once
#include <windows.h>

inline constexpr wchar_t kKitchenTableClass[] = L"KitchenTable.Flutter.MainWindow";

bool RestoreExistingWindow();
void SetTrayEnglish(bool value);
void StartTray(HWND window);
void StopTray();
void RestoreFromTray(HWND window);
bool ExitFromTray(HWND window);
bool HandleTray(UINT message, WPARAM wparam, LPARAM lparam);
