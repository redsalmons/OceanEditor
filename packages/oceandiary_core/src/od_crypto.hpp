#pragma once
#include "od_common.hpp"

namespace od::crypto {

constexpr size_t kKeyLen = 32;
constexpr size_t kXNonceLen = 24;
constexpr size_t kTagLen = 16;

// XChaCha20-Poly1305 (HChaCha20 subkey + OpenSSL ChaCha20-Poly1305). Output is ciphertext || 16-byte tag.
Bytes hchacha20(const Bytes& key, const Bytes& nonce16);
Bytes xchacha_seal(const Bytes& key, const Bytes& nonce24, const Bytes& aad, const Bytes& plaintext);
Bytes xchacha_open(const Bytes& key, const Bytes& nonce24, const Bytes& aad, const Bytes& ct_and_tag);

struct KeyPair {
  Bytes secret;  // 32-byte raw private key / seed
  Bytes pub;     // 32-byte raw public key
};

KeyPair ed25519_generate();
Bytes ed25519_public_from_secret(const Bytes& secret);
Bytes ed25519_sign(const Bytes& secret, const Bytes& msg);
bool ed25519_verify(const Bytes& pub, const Bytes& msg, const Bytes& sig);

KeyPair x25519_generate();

// HPKE base mode: DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, ChaCha20-Poly1305 (RFC 9180).
struct HpkeSealed {
  Bytes enc;
  Bytes ct;
};
HpkeSealed hpke_seal(const Bytes& recipient_pub, const Bytes& info, const Bytes& aad, const Bytes& plaintext);
Bytes hpke_open(const Bytes& recipient_secret, const Bytes& enc, const Bytes& info, const Bytes& aad, const Bytes& ct);

}  // namespace od::crypto
