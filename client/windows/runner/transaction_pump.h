#pragma once

#include <chrono>
#include <condition_variable>
#include <deque>
#include <functional>
#include <mutex>
#include <utility>
#include <vector>

// The Firebase update callback owns the native transaction. Only that thread
// may run a synchronous Get. Neither the UI nor cancellation waits for Get.
template <class Transaction, class Result, class Command>
class TransactionPump {
 public:
  using ReadTask = std::function<void(Transaction*)>;
  enum class Status { kReceived, kCancelled, kTimedOut };

  void Reset() {
    std::lock_guard<std::mutex> lock(mutex_);
    received_ = false;
    accepting_ = !cancelled_;
    writes_.clear();
  }

  void Read(ReadTask task) {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (accepting_ && reads_.size() < 500) {
        reads_.push_back(std::move(task));
        wake_.notify_one();
        return;
      }
    }
    task(nullptr);
  }

  void Complete(Result result, std::vector<Command> writes) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!accepting_) return;
    result_ = result;
    writes_ = std::move(writes);
    received_ = true;
    accepting_ = false;
    wake_.notify_one();
  }

  void Cancel() {
    std::lock_guard<std::mutex> lock(mutex_);
    cancelled_ = true;
    accepting_ = false;
    wake_.notify_one();
  }

  Status WaitFor(Transaction& transaction, std::chrono::milliseconds timeout,
                 Result& result, std::vector<Command>& commands) {
    using Clock = std::chrono::steady_clock;
    const auto deadline = Clock::now() + timeout;
    std::unique_lock<std::mutex> lock(mutex_);
    Status status = Status::kTimedOut;
    while (wake_.wait_until(lock, deadline, [this] {
      return cancelled_ || received_ || !reads_.empty();
    })) {
      if (cancelled_) {
        status = Status::kCancelled;
        break;
      }
      if (Clock::now() >= deadline) break;
      if (received_) {
        result = result_;
        commands = std::move(writes_);
        status = Status::kReceived;
        break;
      }
      auto task = std::move(reads_.front());
      reads_.pop_front();
      lock.unlock();
      task(&transaction);
      task = nullptr;
      lock.lock();
    }
    accepting_ = false;
    auto pending = std::move(reads_);
    lock.unlock();
    for (auto& task : pending) task(nullptr);
    return status;
  }

 private:
  std::mutex mutex_;
  std::condition_variable wake_;
  bool accepting_ = false;
  bool cancelled_ = false;
  bool received_ = false;
  Result result_{};
  std::vector<Command> writes_;
  std::deque<ReadTask> reads_;
};
