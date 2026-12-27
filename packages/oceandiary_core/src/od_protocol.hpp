#pragma once
#include <map>

#include "od_common.hpp"
#include "od_identity.hpp"

namespace od::proto {

constexpr const char* kAlgXChaCha = "XCHACHA20-POLY1305";
constexpr const char* kAlgNone = "NONE";
constexpr const char* kAlgHpke = "HPKE-X25519-HKDF-SHA256-CHACHA20POLY1305";

constexpr const char* kZipDeflate = "deflate";
constexpr const char* kZipNone = "none";

// Every RFC 822 mail stays within 5 MiB. All mails carry their raw payload as the body — base64(nonce || ciphertext
// || tag) for encrypted types, base64(JSON) for plaintext types — so bodies are ~1.37x wire size. Plaintext chunks
// are capped at 3.5 MiB, leaving room for headers.
constexpr size_t kMaxMailBytes = 5 * 1024 * 1024;
constexpr size_t kMaxChunkPlain = 3584 * 1024;

constexpr const char* kPubkeyAnnounce = "pubkey_announce";
constexpr const char* kDeviceRevoke = "device_revoke";
constexpr const char* kMailChunk = "mail_chunk";
constexpr const char* kEnvelopeCode = "envelope_code";
constexpr const char* kEnvelopeUpdate = "envelope_update";
constexpr const char* kLateJoinReq = "late_join_envelope_req";

// One protocol mail. `h` holds X-DAIRY-* headers keyed without the prefix (VERSION, ID, REV, TYPE, CORR-ID,
// SERIAL-NO, CHUNK-ID, CHUNK, CHUNK-TOTAL, CHUNK-SHA256, BASE-REV).
// mail_chunk mails carry no shell: `body` is nonce || ciphertext || tag. Other types keep a shell in memory; on the
// wire its fields ride as X-DAIRY-{V,ALG,ZIP,PLAIN-SIZE,ENTRIES,SIG} headers while the body is the raw payload bytes.
// envelope_code shell: {v, entries, alg, zip, nonce, meta, sig}; other types: {v, alg, nonce, payload, sig}.
struct Message {
  std::string from, to, subject, message_id, date;
  std::map<std::string, std::string> h;
  json shell;
  Bytes body;

  const std::string& type() const { return h.at("TYPE"); }
  bool binary() const { return type() == kMailChunk; }
  std::string get(const std::string& k) const {
    auto it = h.find(k);
    return it == h.end() ? "" : it->second;
  }
};

Message make_message(const std::string& from, const std::string& to, const std::string& type, const std::string& sender_serial,
                     const std::string& dairy_id = "", int64_t rev = 0, const std::string& corr_id = "");

std::string to_rfc822(const Message& m);
Message from_rfc822(const std::string& raw, bool stored_legacy_shell = false);

Bytes aad(const Message& m);
Bytes signing_input(const Message& m);
void sign(Message& m, const Bytes& dev_secret);
bool verify_signature(const Message& m, const Bytes& dev_pub);

void seal_payload(Message& m, const Bytes& dek, const json& plaintext);
json open_payload(const Message& m, const Bytes& dek);
void plain_payload(Message& m, const json& payload);
json read_plain_payload(const Message& m);

// Body mail: deflate (kept only if smaller) -> XChaCha20-Poly1305 with AAD over the headers. Returns the zip used.
std::string seal_chunk(Message& m, const Bytes& dek, const Bytes& plain);
Bytes open_chunk(const Message& m, const Bytes& dek, const std::string& zip, size_t plain_size);

// Envelope: DEK entries in clear, revision metadata compressed and encrypted with the DEK.
void seal_envelope(Message& m, const Bytes& dek, const json& meta, const json& entries);
json open_envelope_meta(const Message& m, const Bytes& dek);

json wrap_dek_entry(const Bytes& dek, const Bytes& target_enc_pub, const std::string& target_serial, const std::string& dairy_id,
                    int64_t rev, const std::string& corr_id, const std::string& sender_serial);
Bytes unwrap_dek_entry(const json& entry, const Bytes& enc_secret, const std::string& dairy_id, int64_t rev,
                       const std::string& corr_id, const std::string& sender_serial);

struct DeviceRecord {
  std::string serial_no, account_id, device_name, cert_fp;
  Bytes dev_cert, ca_cert, enc_pub, dev_pub;
  json endorsements = json::array();  // endorsements issued BY this device for other devices
};

json make_pubkey_announce(const Identity& id, const json& endorsements);
// Verifies serial_no == fingerprint(CA), certificate chain, cert_fp and key consistency.
DeviceRecord parse_pubkey_announce(const json& payload, int64_t at);
// {target_serial_no, target_cert_fp, target_enc_pk, by_serial_no, sig}
json make_endorsement(const Identity& endorser, const DeviceRecord& target);
bool verify_endorsement(const json& endorsement, const Bytes& endorser_dev_pub);

}  // namespace od::proto
