#pragma once
#include "od_common.hpp"

namespace od::cert {

constexpr int kValidityDays = 36525;  // 100 years

struct Info {
  Bytes der;
  Bytes ed25519_pub;
  std::string fingerprint;  // sha256_<hex of DER>
  std::string subject_cn;
  std::string issuer_cn;
  int64_t not_before = 0;
  int64_t not_after = 0;
  bool is_ca = false;
};

std::string fingerprint(const Bytes& der);

// Self-signed Ed25519 identity CA (CA:TRUE). serial_no = fingerprint(ca_der).
Bytes make_identity_ca(const Bytes& ca_secret, const std::string& common_name);
// Device certificate signed by the identity CA (CA:FALSE, digitalSignature).
Bytes make_device_cert(const Bytes& ca_secret, const Bytes& ca_der, const Bytes& device_pub, const std::string& common_name);

Info parse(const Bytes& der);

// Verifies: CA is self-signed CA:TRUE, device cert is CA:FALSE signed by that CA, both valid at `at`.
// Throws Error(CERT_*) on the first failed check.
void verify_chain(const Bytes& device_der, const Bytes& ca_der, int64_t at);

}  // namespace od::cert
