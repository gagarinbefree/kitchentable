#include "transaction_pump.h"
#include <windows.h>
#include "ui_watchdog.h"
#include <atomic>
#include <cassert>
#include <future>
#include <thread>
#include <vector>
#include <cstdio>

using namespace std::chrono_literals;
using Pump = TransactionPump<int, int, int>;
int main(int argc, char**) {
  StallTracker tracker;
  assert(tracker.Sample(false, 500) == 0);
  assert(tracker.Sample(false, 2000) == 2000);
  assert(tracker.Sample(false, 4900) == 0);
  assert(tracker.Sample(false, 5000) == 5000);
  assert(tracker.Sample(false, 9500) == 0);
  assert(tracker.Sample(true, 9800) == -9800);
  assert(tracker.Sample(true, 20000) == 0);
  assert(tracker.Sample(false, 20900) == 0);
  assert(tracker.Sample(true, 21000) == 0);
  Pump pump;
  std::promise<void> blocked, resume;
  auto gate = resume.get_future();
  std::atomic<int> order{0};
  int tx = 7;
  int result = 0;
  std::vector<int> writes;
  auto ui = std::this_thread::get_id();
  pump.Reset();
  auto sdk = std::async(std::launch::async, [&] {
    return pump.WaitFor(tx, 45s, result, writes);
  });
  const auto before = GetTickCount64();
  pump.Read([&](int* current) {
    assert(current == &tx && std::this_thread::get_id() != ui);
    blocked.set_value();
    gate.wait();
    assert(++order == 1);
  });
  assert(blocked.get_future().wait_for(2s) == std::future_status::ready);
  pump.Read([&](int* current) { assert(current == &tx && ++order == 2); });
  assert(GetTickCount64() - before < 2000);
  HWND window = CreateWindowW(L"STATIC",L"",0,0,0,0,0,HWND_MESSAGE,nullptr,nullptr,nullptr);
  assert(window);
  auto probe = std::async(std::launch::async, [&] {
    const int count = argc > 1 ? 300 : 5;
    for(int i=0;i<count;++i) {
      DWORD_PTR value{};
      assert(SendMessageTimeout(window, WM_NULL, 0, 0, SMTO_BLOCK, 500, &value));
      Sleep(100);
    }
    printf("%d/%d UI probes passed during delayed read\n",count,count);
  });
  MSG msg{};
  while(probe.wait_for(1ms)!=std::future_status::ready)
    PeekMessage(&msg, nullptr, 0, 0, PM_NOREMOVE);
  probe.get();
  DestroyWindow(window);
  resume.set_value();
  for(int n=0;n<2000 && order!=2;++n) Sleep(1);
  assert(order==2);
  pump.Complete(9,{42});
  assert(sdk.get()==Pump::Status::kReceived && result==9 && writes.at(0)==42);
  bool rejected=false;
  pump.Read([&](int* current){rejected=current==nullptr;});
  assert(rejected);
  pump.Reset();
  assert(pump.WaitFor(tx,5ms,result,writes)==Pump::Status::kTimedOut);
  pump.Reset();
  pump.Cancel();
  assert(pump.WaitFor(tx,10ms,result,writes)==Pump::Status::kCancelled);
  puts("Read order, completion, expired reads, timeout and cancellation passed");
}
