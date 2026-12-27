#pragma once
#include <optional>

#include "od_protocol.hpp"

namespace od::wire {

// The outer codec deliberately has no access to device trust, the outbox or a mailbox.
// approve is a public, signed pairing approval: it carries no secret, only the approver's identity and the approved fingerprint.
enum class Kind { hello, sealed, approve };
struct Packet {
  Kind kind;
  Bytes body;  // decoded MIME body
};
struct PeerKeys {
  Bytes signing, encryption;
  std::string fingerprint;
};

const char* route_name(Kind kind);
constexpr size_t kMaxRecipients = 64;  // bounds anonymous HPKE trials per mail
Packet make_hello(const Identity& id);
std::string pairing_fingerprint(const Bytes& signing, const Bytes& encryption);
PeerKeys verify_hello(const Packet& packet);
Bytes pack_message(const proto::Message& message);
proto::Message unpack_message(const Bytes& payload);
Packet seal(const Bytes& payload, const std::vector<Bytes>& recipients, Bytes* content_key = nullptr, const Bytes* retry_key = nullptr);
// No matching slot is normal. A matched slot with a damaged ciphertext is an error.
std::optional<Bytes> open(const Packet& packet, const Bytes& recipient_secret, Bytes* content_key = nullptr);
Bytes open_with_key(const Packet& packet, const Bytes& content_key);
std::string write_mail(const Packet& packet, const std::string& from, const std::string& to, std::string* emitted_id = nullptr,
                       const std::string& fixed_id = {});
size_t sealed_mail_size(size_t payload_size, size_t recipients, const std::string& address);
Packet read_mail(const std::string& raw, std::string* message_id = nullptr);

}  // namespace od::wire
