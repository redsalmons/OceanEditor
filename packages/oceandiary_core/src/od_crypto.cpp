#include "od_crypto.hpp"

#include <openssl/evp.h>
#include <openssl/hpke.h>
#include <openssl/err.h>

#include <memory>

namespace od::crypto {

namespace {
template <typename T, void (*F)(T*)>
struct Deleter {
  void operator()(T* p) const { if (p) F(p); }
};
using PKey = std::unique_ptr<EVP_PKEY, Deleter<EVP_PKEY, EVP_PKEY_free>>;
using CipherCtx = std::unique_ptr<EVP_CIPHER_CTX, Deleter<EVP_CIPHER_CTX, EVP_CIPHER_CTX_free>>;
using MdCtx = std::unique_ptr<EVP_MD_CTX, Deleter<EVP_MD_CTX, EVP_MD_CTX_free>>;
using HpkeCtx = std::unique_ptr<OSSL_HPKE_CTX, Deleter<OSSL_HPKE_CTX, OSSL_HPKE_CTX_free>>;

[[noreturn]] void fail(const char* code, const char* what) {
  unsigned long e = ERR_get_error();
  char buf[160] = {0};
  if (e) ERR_error_string_n(e, buf, sizeof buf);
  ERR_clear_error();
  throw Error(code, std::string(what) + (buf[0] ? std::string(": ") + buf : ""));
}

inline uint32_t rotl(uint32_t v, int c) { return (v << c) | (v >> (32 - c)); }
inline uint32_t load_le(const uint8_t* p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }
inline void store_le(uint8_t* p, uint32_t v) { p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24; }

#define QR(a, b, c, d)         \
  a += b; d ^= a; d = rotl(d, 16); \
  c += d; b ^= c; b = rotl(b, 12); \
  a += b; d ^= a; d = rotl(d, 8);  \
  c += d; b ^= c; b = rotl(b, 7);
}  // namespace

Bytes hchacha20(const Bytes& key, const Bytes& nonce16) {
  if (key.size() != 32 || nonce16.size() != 16) throw Error("BAD_ARG", "hchacha20 sizes");
  uint32_t x[16] = {0x61707865, 0x3320646e, 0x79622d32, 0x6b206574};
  for (int i = 0; i < 8; ++i) x[4 + i] = load_le(&key[i * 4]);
  for (int i = 0; i < 4; ++i) x[12 + i] = load_le(&nonce16[i * 4]);
  for (int i = 0; i < 10; ++i) {
    QR(x[0], x[4], x[8], x[12]) QR(x[1], x[5], x[9], x[13]) QR(x[2], x[6], x[10], x[14]) QR(x[3], x[7], x[11], x[15])
    QR(x[0], x[5], x[10], x[15]) QR(x[1], x[6], x[11], x[12]) QR(x[2], x[7], x[8], x[13]) QR(x[3], x[4], x[9], x[14])
  }
  Bytes out(32);
  for (int i = 0; i < 4; ++i) store_le(&out[i * 4], x[i]);
  for (int i = 0; i < 4; ++i) store_le(&out[16 + i * 4], x[12 + i]);
  return out;
}

namespace {
Bytes subkey_and_iv(const Bytes& key, const Bytes& nonce24, Bytes& iv12) {
  if (key.size() != kKeyLen || nonce24.size() != kXNonceLen) throw Error("BAD_ARG", "xchacha key/nonce size");
  Bytes sub = hchacha20(key, Bytes(nonce24.begin(), nonce24.begin() + 16));
  iv12.assign(12, 0);
  std::copy(nonce24.begin() + 16, nonce24.end(), iv12.begin() + 4);
  return sub;
}
}  // namespace

Bytes xchacha_seal(const Bytes& key, const Bytes& nonce24, const Bytes& aad, const Bytes& pt) {
  Bytes iv;
  Bytes sub = subkey_and_iv(key, nonce24, iv);
  CipherCtx ctx(EVP_CIPHER_CTX_new());
  int len = 0;
  Bytes out(pt.size() + kTagLen);
  if (EVP_EncryptInit_ex(ctx.get(), EVP_chacha20_poly1305(), nullptr, sub.data(), iv.data()) != 1) fail("AEAD_FAILED", "init");
  if (!aad.empty() && EVP_EncryptUpdate(ctx.get(), nullptr, &len, aad.data(), (int)aad.size()) != 1) fail("AEAD_FAILED", "aad");
  int total = 0;
  if (!pt.empty()) {
    if (EVP_EncryptUpdate(ctx.get(), out.data(), &len, pt.data(), (int)pt.size()) != 1) fail("AEAD_FAILED", "encrypt");
    total = len;
  }
  if (EVP_EncryptFinal_ex(ctx.get(), out.data() + total, &len) != 1) fail("AEAD_FAILED", "final");
  if (EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_AEAD_GET_TAG, kTagLen, out.data() + pt.size()) != 1) fail("AEAD_FAILED", "tag");
  secure_zero(sub);
  return out;
}

Bytes xchacha_open(const Bytes& key, const Bytes& nonce24, const Bytes& aad, const Bytes& ct) {
  if (ct.size() < kTagLen) throw Error("AEAD_FAILED", "ciphertext too short");
  Bytes iv;
  Bytes sub = subkey_and_iv(key, nonce24, iv);
  size_t n = ct.size() - kTagLen;
  CipherCtx ctx(EVP_CIPHER_CTX_new());
  int len = 0, total = 0;
  Bytes out(n);
  if (EVP_DecryptInit_ex(ctx.get(), EVP_chacha20_poly1305(), nullptr, sub.data(), iv.data()) != 1) fail("AEAD_FAILED", "init");
  if (!aad.empty() && EVP_DecryptUpdate(ctx.get(), nullptr, &len, aad.data(), (int)aad.size()) != 1) fail("AEAD_FAILED", "aad");
  if (n) {
    if (EVP_DecryptUpdate(ctx.get(), out.data(), &len, ct.data(), (int)n) != 1) fail("AEAD_FAILED", "decrypt");
    total = len;
  }
  Bytes tag(ct.end() - kTagLen, ct.end());
  if (EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_AEAD_SET_TAG, kTagLen, tag.data()) != 1) fail("AEAD_FAILED", "set tag");
  secure_zero(sub);
  if (EVP_DecryptFinal_ex(ctx.get(), out.data() + total, &len) != 1) {
    ERR_clear_error();
    throw Error("AEAD_AUTH_FAILED", "authentication failed");
  }
  return out;
}

namespace {
KeyPair generate(int type) {
  PKey pkey;
  EVP_PKEY* raw = nullptr;
  std::unique_ptr<EVP_PKEY_CTX, Deleter<EVP_PKEY_CTX, EVP_PKEY_CTX_free>> ctx(EVP_PKEY_CTX_new_id(type, nullptr));
  if (!ctx || EVP_PKEY_keygen_init(ctx.get()) != 1 || EVP_PKEY_keygen(ctx.get(), &raw) != 1) fail("KEYGEN_FAILED", "keygen");
  pkey.reset(raw);
  KeyPair kp;
  size_t n = 32;
  kp.secret.resize(n);
  kp.pub.resize(n);
  if (EVP_PKEY_get_raw_private_key(pkey.get(), kp.secret.data(), &n) != 1) fail("KEYGEN_FAILED", "export private");
  n = 32;
  if (EVP_PKEY_get_raw_public_key(pkey.get(), kp.pub.data(), &n) != 1) fail("KEYGEN_FAILED", "export public");
  return kp;
}
}  // namespace

KeyPair ed25519_generate() { return generate(EVP_PKEY_ED25519); }
KeyPair x25519_generate() { return generate(EVP_PKEY_X25519); }

Bytes ed25519_public_from_secret(const Bytes& secret) {
  PKey pk(EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, nullptr, secret.data(), secret.size()));
  if (!pk) fail("BAD_KEY", "ed25519 private key");
  Bytes pub(32);
  size_t n = 32;
  if (EVP_PKEY_get_raw_public_key(pk.get(), pub.data(), &n) != 1) fail("BAD_KEY", "ed25519 public");
  return pub;
}

Bytes ed25519_sign(const Bytes& secret, const Bytes& msg) {
  PKey pk(EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, nullptr, secret.data(), secret.size()));
  if (!pk) fail("BAD_KEY", "ed25519 private key");
  MdCtx ctx(EVP_MD_CTX_new());
  size_t siglen = 64;
  Bytes sig(siglen);
  if (EVP_DigestSignInit(ctx.get(), nullptr, nullptr, nullptr, pk.get()) != 1 ||
      EVP_DigestSign(ctx.get(), sig.data(), &siglen, msg.data(), msg.size()) != 1)
    fail("SIGN_FAILED", "ed25519 sign");
  sig.resize(siglen);
  return sig;
}

bool ed25519_verify(const Bytes& pub, const Bytes& msg, const Bytes& sig) {
  PKey pk(EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, nullptr, pub.data(), pub.size()));
  if (!pk || sig.size() != 64) {
    ERR_clear_error();
    return false;
  }
  MdCtx ctx(EVP_MD_CTX_new());
  bool ok = EVP_DigestVerifyInit(ctx.get(), nullptr, nullptr, nullptr, pk.get()) == 1 &&
            EVP_DigestVerify(ctx.get(), sig.data(), sig.size(), msg.data(), msg.size()) == 1;
  ERR_clear_error();
  return ok;
}

namespace {
OSSL_HPKE_SUITE hpke_suite() {
  return OSSL_HPKE_SUITE{OSSL_HPKE_KEM_ID_X25519, OSSL_HPKE_KDF_ID_HKDF_SHA256, OSSL_HPKE_AEAD_ID_CHACHA_POLY1305};
}
}  // namespace

HpkeSealed hpke_seal(const Bytes& rpub, const Bytes& info, const Bytes& aad, const Bytes& pt) {
  HpkeCtx ctx(OSSL_HPKE_CTX_new(OSSL_HPKE_MODE_BASE, hpke_suite(), OSSL_HPKE_ROLE_SENDER, nullptr, nullptr));
  if (!ctx) fail("HPKE_FAILED", "ctx");
  Bytes enc(OSSL_HPKE_get_public_encap_size(hpke_suite()));
  size_t enclen = enc.size();
  if (OSSL_HPKE_encap(ctx.get(), enc.data(), &enclen, rpub.data(), rpub.size(), info.data(), info.size()) != 1)
    fail("HPKE_FAILED", "encap");
  enc.resize(enclen);
  size_t ctlen = OSSL_HPKE_get_ciphertext_size(hpke_suite(), pt.size());
  Bytes ct(ctlen);
  if (OSSL_HPKE_seal(ctx.get(), ct.data(), &ctlen, aad.data(), aad.size(), pt.data(), pt.size()) != 1)
    fail("HPKE_FAILED", "seal");
  ct.resize(ctlen);
  return {enc, ct};
}

Bytes hpke_open(const Bytes& rsecret, const Bytes& enc, const Bytes& info, const Bytes& aad, const Bytes& ct) {
  PKey sk(EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, nullptr, rsecret.data(), rsecret.size()));
  if (!sk) fail("BAD_KEY", "x25519 private key");
  HpkeCtx ctx(OSSL_HPKE_CTX_new(OSSL_HPKE_MODE_BASE, hpke_suite(), OSSL_HPKE_ROLE_RECEIVER, nullptr, nullptr));
  if (!ctx) fail("HPKE_FAILED", "ctx");
  if (OSSL_HPKE_decap(ctx.get(), enc.data(), enc.size(), sk.get(), info.data(), info.size()) != 1) fail("HPKE_FAILED", "decap");
  Bytes pt(ct.size());
  size_t ptlen = pt.size();
  if (OSSL_HPKE_open(ctx.get(), pt.data(), &ptlen, aad.data(), aad.size(), ct.data(), ct.size()) != 1) {
    ERR_clear_error();
    throw Error("HPKE_AUTH_FAILED", "hpke open failed");
  }
  pt.resize(ptlen);
  return pt;
}

}  // namespace od::crypto
