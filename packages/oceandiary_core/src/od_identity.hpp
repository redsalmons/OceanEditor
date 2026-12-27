#pragma once
#include "od_common.hpp"

namespace od {

// Local device identity. The secret blob (private keys + local data key) is never written by the core:
// the host app stores it in the platform secure store (Keychain / Keystore / DPAPI / libsecret).
struct Identity {
  std::string account_id;
  std::string device_name;
  Bytes ca_cert, ca_secret;
  Bytes dev_cert, dev_secret;
  Bytes enc_secret, enc_pub;  // X25519 (DEK wrapping)
  Bytes local_key;            // 32 bytes, encrypts note content at rest

  std::string serial_no() const;  // fingerprint of identity CA certificate
  std::string cert_fp() const;    // fingerprint of device certificate

  static Identity generate(const std::string& account_id, const std::string& device_name);
  Bytes to_secret_blob() const;
  static Identity from_secret_blob(const Bytes& blob);
};

}  // namespace od
