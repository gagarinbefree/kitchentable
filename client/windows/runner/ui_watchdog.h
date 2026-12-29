#pragma once

#include <windows.h>
#include <cstdint>
#include <thread>

// Positive values mark thresholds, negative values mark recovery.
class StallTracker {
 public:
  int64_t Sample(bool responsive, int64_t now) {
    const auto elapsed = now - last_ok_;
    if (responsive) {
      last_ok_ = now;
      const bool recovered = reported_ != 0;
      reported_ = 0;
      return recovered ? -elapsed : 0;
    }
    const int threshold = elapsed >= 5000 ? 5000 : elapsed >= 2000 ? 2000 : 0;
    if (threshold <= reported_) return 0;
    reported_ = threshold;
    return elapsed;
  }

 private:
  int64_t last_ok_ = 0;
  int reported_ = 0;
};

class UiWatchdog {
 public:
  ~UiWatchdog() { Stop(); }
  void Start(HWND window) {
    Stop();
    stop_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!stop_) return;
    worker_ = std::thread([this, window] {
      StallTracker tracker;
      tracker.Sample(true, Now());
      while (WaitForSingleObject(stop_, 500) == WAIT_TIMEOUT) {
        DWORD_PTR unused{};
        const bool ok = SendMessageTimeoutW(window, WM_NULL, 0, 0,
            SMTO_BLOCK | SMTO_ERRORONEXIT, 250, &unused) != 0;
        if (!IsWindow(window)) break;
        const auto sample = tracker.Sample(ok, Now());
        if (!sample) continue;
        // A single, bounded record survives termination of a hung process.
        RegSetKeyValueW(HKEY_CURRENT_USER, key_, L"WindowStall", REG_QWORD,
                        &sample, sizeof(sample));
      }
    });
  }

  void Stop() {
    if (!stop_) return;
    SetEvent(stop_);
    worker_.join();
    CloseHandle(stop_);
    stop_ = nullptr;
  }

  int64_t Pending() const {
    int64_t value = 0;
    DWORD size = sizeof(value);
    return RegGetValueW(HKEY_CURRENT_USER, key_, L"WindowStall", RRF_RT_REG_QWORD,
                        nullptr, &value, &size) == ERROR_SUCCESS ? value : 0;
  }
  void Acknowledge(int64_t value) const {
    if (value && value == Pending())
      RegDeleteKeyValueW(HKEY_CURRENT_USER, key_, L"WindowStall");
  }

 private:
  static int64_t Now() {
    ULONGLONG ticks{};
    QueryUnbiasedInterruptTime(&ticks);  // Excludes sleep and hibernation.
    return static_cast<int64_t>(ticks / 10000);
  }
  static constexpr auto key_ = L"Software\\KitchenTable";
  HANDLE stop_ = nullptr;
  std::thread worker_;
};
