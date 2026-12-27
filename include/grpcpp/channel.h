#ifndef GRPCPP_CHANNEL_H
#define GRPCPP_CHANNEL_H

#include <grpc_lite/grpc_lite.hpp>
#include <grpcpp/channel_arguments.h>
#include <grpcpp/client_context.h>
#include <grpcpp/impl/blocking_call.h>
#include <grpcpp/security/credentials.h>
#include <grpcpp/support/status.h>


#include <memory>
#include <string>
#include <utility>

namespace grpc {

class ChannelInterface {
 public:
  virtual ~ChannelInterface() = default;
  virtual Status CallUnary(const std::string& method, ClientContext* context,
                           const std::string& request,
                           std::string* response) = 0;

  virtual std::shared_ptr<internal::BlockingCallState> OpenRawStream(
      const std::string&, ClientContext* context) {
    return internal::BlockingCallState::Failed(
        context, {StatusCode::UNIMPLEMENTED,
                  "channel does not support server streaming"});
  }
};

namespace internal {

class UnaryCallCancellation final : public CancellationTarget {
 public:
  UnaryCallCancellation() {
    available_ = grpc_lite::Cancellation::Create(&cancellation_).ok();
  }

  void Cancel() noexcept override { cancellation_.Cancel(); }
  bool available() const { return available_; }
  grpc_lite::Cancellation* native() { return &cancellation_; }

 private:
  grpc_lite::Cancellation cancellation_;
  bool available_ = false;
};

}  // namespace internal

class Channel final : public ChannelInterface,
                      public std::enable_shared_from_this<Channel> {
 public:
  ~Channel() override {
    Shutdown();
    Wait();
  }
  Channel(const Channel&) = delete;
  Channel& operator=(const Channel&) = delete;

  Status CallUnary(const std::string& method, ClientContext* context,
                   const std::string& request,
                   std::string* response) override {
    if (!construction_status_.ok()) return construction_status_;
    if (context == nullptr || response == nullptr) {
      return {StatusCode::INVALID_ARGUMENT, "null unary call argument"};
    }

    auto cancellation = std::make_shared<internal::UnaryCallCancellation>();
    if (!cancellation->available()) {
      const Status status{StatusCode::RESOURCE_EXHAUSTED,
                          "failed to create unary cancellation"};
      context->CompleteCall(cancellation.get(), {}, {});
      return status;
    }
    if (!context->RegisterCancellation(cancellation)) {
      context->CompleteCall(cancellation.get(), {}, {});
      return {StatusCode::CANCELLED, "call cancelled before start"};
    }

    grpc_lite::Metadata metadata;
    grpc_lite::Error error = grpc_lite::Metadata::Create(&metadata);
    if (!error.ok()) {
      const Status status = internal::ErrorStatus(error);
      context->CompleteCall(cancellation.get(), {}, {});
      return status;
    }
    for (const auto& entry : context->metadata_) {
      error = metadata.Add(entry.first, entry.second);
      if (!error.ok()) {
        const Status status = internal::ErrorStatus(error);
        context->CompleteCall(cancellation.get(), {}, {});
        return status;
      }
    }

    grpc_lite::UnaryCallOptions options;
    options.metadata = &metadata;
    options.request_compression = compression_;
    context->ApplyDeadline(options);

    grpc_lite::UnaryCallResult result;
    error = channel_.CallUnary(method, request, options, &result,
                               cancellation->native());
    if (!error.ok()) {
      const Status status = internal::ErrorStatus(error);
      context->CompleteCall(cancellation.get(), {}, {});
      return status;
    }

    ClientContext::MetadataMap initial_metadata;
    for (const auto& entry : result.initial_metadata) {
      initial_metadata.emplace(entry.first, entry.second);
    }
    ClientContext::MetadataMap trailing_metadata;
    for (const auto& entry : result.trailing_metadata) {
      trailing_metadata.emplace(entry.first, entry.second);
    }
    context->CompleteCall(cancellation.get(), std::move(initial_metadata),
                          std::move(trailing_metadata));

    Status status = internal::NativeStatus(std::move(result.status));
    if (!status.ok()) return status;
    *response = std::move(result.payload);
    return status;
  }

  std::shared_ptr<internal::BlockingCallState> OpenRawStream(
      const std::string& method, ClientContext* context) override {
    if (context == nullptr) {
      return internal::BlockingCallState::Failed(
          context, {StatusCode::INVALID_ARGUMENT, "null client context"});
    }
    if (!construction_status_.ok()) {
      return internal::BlockingCallState::Failed(context,
                                                 construction_status_);
    }
    return internal::BlockingCallState::Open(channel_, method, context,
                                             compression_,
                                             weak_from_this().lock());
  }

  void Shutdown() {
    if (channel_ready_) channel_.Shutdown();
  }
  void Wait() {
    if (channel_ready_) channel_.Wait();
  }

 private:
  friend std::shared_ptr<Channel> CreateChannel(
      const std::string&, const std::shared_ptr<class ChannelCredentials>&);
  friend std::shared_ptr<Channel> CreateCustomChannel(
      const std::string&, const std::shared_ptr<class ChannelCredentials>&,
      const ChannelArguments&);

  Channel(const std::string& target,
          const std::shared_ptr<ChannelCredentials>& credentials,
          const ChannelArguments& arguments) {
    if (credentials == nullptr || !credentials->is_insecure()) {
      construction_status_ = {
          StatusCode::UNIMPLEMENTED,
          "only insecure channel credentials are supported"};
      return;
    }
    if (!arguments.status_.ok()) {
      construction_status_ = arguments.status_;
      return;
    }
    grpc_lite::ChannelOptions options = arguments.options_;
    const grpc_lite::Error error = grpc_lite::Channel::CreateManaged(
        nullptr, target, std::move(options), &channel_);
    if (!error.ok()) {
      construction_status_ = internal::ErrorStatus(error);
      return;
    }
    compression_ = arguments.compression_;
    channel_ready_ = true;
  }

  grpc_lite::Channel channel_;
  grpc_lite::Compression compression_ = grpc_lite::Compression::Identity;
  Status construction_status_;
  bool channel_ready_ = false;
};

}  // namespace grpc

#endif
