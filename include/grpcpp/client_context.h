#ifndef GRPCPP_CLIENT_CONTEXT_H
#define GRPCPP_CLIENT_CONTEXT_H

#include <chrono>
#include <cmath>
#include <cstdint>
#include <limits>
#include <map>
#include <memory>
#include <mutex>
#include <string>

namespace grpc {

class Channel;
namespace internal {
class CancellationTarget {
 public:
  virtual ~CancellationTarget() = default;
  virtual void Cancel() noexcept = 0;
};
class BlockingCallState;
}  // namespace internal

class ClientContext {
 public:
  using MetadataMap = std::multimap<std::string, std::string>;

  ClientContext() = default;
  ClientContext(const ClientContext&) = delete;
  ClientContext& operator=(const ClientContext&) = delete;

  void AddMetadata(const std::string& key, const std::string& value) {
    metadata_.emplace(key, value);
  }

  template <typename Clock, typename Duration>
  void set_deadline(std::chrono::time_point<Clock, Duration> deadline) {
    using TimePoint = std::chrono::time_point<Clock, Duration>;
    if (deadline == TimePoint::min()) {
      deadline_extreme_ = -1;
      has_deadline_ = true;
      return;
    }
    if (deadline == TimePoint::max()) {
      deadline_extreme_ = 1;
      has_deadline_ = true;
      return;
    }
    const long double clock_deadline =
        std::chrono::duration<long double>(deadline.time_since_epoch()).count();
    const long double clock_now = std::chrono::duration<long double>(
                                      Clock::now().time_since_epoch()).count();
    const long double system_now = std::chrono::duration<long double>(
                                       std::chrono::system_clock::now().time_since_epoch()).count();
    deadline_seconds_ = system_now + (clock_deadline - clock_now);
    // Treat an indeterminate deadline as already expired.
    deadline_extreme_ = std::isnan(deadline_seconds_) ? -1 : 0;
    has_deadline_ = true;
  }

  std::chrono::system_clock::time_point deadline() const {
    if (!has_deadline_) return std::chrono::system_clock::time_point::max();
    if (deadline_extreme_ < 0) return std::chrono::system_clock::time_point::min();
    if (deadline_extreme_ > 0) return std::chrono::system_clock::time_point::max();
    const long double minimum = std::chrono::duration<long double>(
                                    std::chrono::system_clock::duration::min()).count();
    const long double maximum = std::chrono::duration<long double>(
                                    std::chrono::system_clock::duration::max()).count();
    if (deadline_seconds_ <= minimum) {
      return std::chrono::system_clock::time_point::min();
    }
    if (deadline_seconds_ >= maximum) {
      return std::chrono::system_clock::time_point::max();
    }
    const auto duration = std::chrono::duration<long double>(deadline_seconds_);
    return std::chrono::system_clock::time_point(
        std::chrono::duration_cast<std::chrono::system_clock::duration>(duration));
  }
  const MetadataMap& GetServerInitialMetadata() const { return initial_metadata_; }
  const MetadataMap& GetServerTrailingMetadata() const { return trailing_metadata_; }

  void TryCancel() noexcept {
    std::shared_ptr<internal::CancellationTarget> target;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (terminal_) return;
      cancelled_ = true;
      target = cancellation_target_.lock();
    }
    if (target) target->Cancel();
  }

 private:
  friend class Channel;
  friend class internal::BlockingCallState;

  template <typename Options>
  void ApplyDeadline(Options& options) const {
    if (has_deadline_) {
      const long double now = std::chrono::duration<long double>(
                                  std::chrono::system_clock::now()
                                      .time_since_epoch())
                                  .count();
      long double seconds = deadline_seconds_ - now;
      if (deadline_extreme_ < 0) {
        seconds = -1;
      } else if (deadline_extreme_ > 0) {
        seconds = std::numeric_limits<long double>::infinity();
      }
      const long double maximum =
          static_cast<long double>(std::numeric_limits<std::uint64_t>::max()) /
          1000000000.0L;
      options.has_timeout = true;
      if (seconds <= 0) {
        options.timeout_ns = 0;
      } else if (seconds >= maximum) {
        options.timeout_ns = std::numeric_limits<std::uint64_t>::max();
      } else {
        options.timeout_ns =
            static_cast<std::uint64_t>(seconds * 1000000000.0L);
      }
    }
  }

  bool RegisterCancellation(
      const std::shared_ptr<internal::CancellationTarget>& target) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (cancelled_ || terminal_) return false;
    cancellation_target_ = target;
    return true;
  }
  void SetInitialMetadata(MetadataMap initial_metadata) {
    std::lock_guard<std::mutex> lock(mutex_);
    initial_metadata_ = std::move(initial_metadata);
  }
  void CompleteCall(const internal::CancellationTarget* target,
                    MetadataMap initial_metadata,
                    MetadataMap trailing_metadata) {
    std::lock_guard<std::mutex> lock(mutex_);
    const auto active = cancellation_target_.lock();
    if (active && active.get() != target) return;
    initial_metadata_ = std::move(initial_metadata);
    trailing_metadata_ = std::move(trailing_metadata);
    cancellation_target_.reset();
    terminal_ = true;
  }

  MetadataMap metadata_;
  MetadataMap initial_metadata_;
  MetadataMap trailing_metadata_;
  long double deadline_seconds_ = 0;
  int deadline_extreme_ = 0;
  bool has_deadline_ = false;
  mutable std::mutex mutex_;
  std::weak_ptr<internal::CancellationTarget> cancellation_target_;
  bool cancelled_ = false;
  bool terminal_ = false;
};

}  // namespace grpc

#endif
