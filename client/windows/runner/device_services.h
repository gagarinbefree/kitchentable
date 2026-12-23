#pragma once

#include <windows.h>
#include <flutter/binary_messenger.h>

void StartDeviceServices(HWND window, flutter::BinaryMessenger* messenger);
bool HandleDeviceServices(UINT message, WPARAM parameter);
void StopDeviceServices();
