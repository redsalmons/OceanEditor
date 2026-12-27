#pragma once
#include "od_common.hpp"

namespace od::mail {
// FFI transports the two resource-scoped bearers as one opaque in-memory credential.
struct ResourceTokens {
  std::string read, send;
  std::string encode() const { return json{{"mail_read", read}, {"mail_send", send}}.dump(); }
  static ResourceTokens decode(const std::string& secret) {
    const auto j = json::parse(secret, nullptr, false);
    if (!j.contains("mail_read") || !j.at("mail_read").is_string() ||
        !j.contains("mail_send") || !j.at("mail_send").is_string())
      throw Error("BAD_CONFIG", "missing resource-specific OAuth tokens");
    return {j.at("mail_read"), j.at("mail_send")};
  }
};
}  // namespace od::mail
