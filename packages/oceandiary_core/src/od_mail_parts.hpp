#pragma once
#include "od_mail.hpp"

namespace od::mail {

enum class Resource { mail_read, mail_send };
struct Sender {
  virtual ~Sender() = default;
  virtual SendResult send(const std::vector<std::string>& raws) = 0;
  virtual json test() = 0;
};
struct Receiver {
  virtual ~Receiver() = default;
  virtual std::string id() const = 0;
  virtual FetchResult fetch_new(std::string& cursor, const std::set<std::string>& self_ids) = 0;
  virtual void mark_processed(const std::vector<std::string>& refs) = 0;
  virtual void mark_failed(const std::vector<std::string>& refs) = 0;
  virtual json test() = 0;
};

class CompositeTransport final : public Transport {
 public:
  CompositeTransport(std::string address, std::unique_ptr<Receiver> receiver, std::unique_ptr<Sender> sender)
      : address_(std::move(address)), receiver_(std::move(receiver)), sender_(std::move(sender)) {}
  std::string id() const override { return receiver_->id(); }
  std::string wire_address() const override { return address_; }
  SendResult send_batch(const std::vector<std::string>& raws) override { return sender_->send(raws); }
  FetchResult fetch_new(std::string& cursor, const std::set<std::string>& self_ids) override {
    return receiver_->fetch_new(cursor, self_ids);
  }
  void mark_processed(const std::vector<std::string>& refs) override { receiver_->mark_processed(refs); }
  void mark_failed(const std::vector<std::string>& refs) override { receiver_->mark_failed(refs); }
  json test();
 private:
  std::string address_;
  std::unique_ptr<Receiver> receiver_;
  std::unique_ptr<Sender> sender_;
};

}  // namespace od::mail
