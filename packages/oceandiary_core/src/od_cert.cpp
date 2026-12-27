#include "od_cert.hpp"

#include <openssl/asn1.h>
#include <openssl/bn.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

#include <memory>

namespace od::cert {

namespace {
template <typename T, void (*F)(T*)>
struct Deleter {
  void operator()(T* p) const { if (p) F(p); }
};
using X509Ptr = std::unique_ptr<X509, Deleter<X509, X509_free>>;
using PKeyPtr = std::unique_ptr<EVP_PKEY, Deleter<EVP_PKEY, EVP_PKEY_free>>;
using ExtPtr = std::unique_ptr<X509_EXTENSION, Deleter<X509_EXTENSION, X509_EXTENSION_free>>;
using BnPtr = std::unique_ptr<BIGNUM, Deleter<BIGNUM, BN_free>>;

[[noreturn]] void fail(const char* code, const std::string& what) {
  unsigned long e = ERR_get_error();
  char buf[160] = {0};
  if (e) ERR_error_string_n(e, buf, sizeof buf);
  ERR_clear_error();
  throw Error(code, what + (buf[0] ? std::string(": ") + buf : ""));
}

X509Ptr from_der(const Bytes& der) {
  const uint8_t* p = der.data();
  X509Ptr x(d2i_X509(nullptr, &p, (long)der.size()));
  if (!x) fail("CERT_PARSE", "invalid X.509 DER");
  return x;
}

Bytes to_der(X509* x) {
  int n = i2d_X509(x, nullptr);
  if (n <= 0) fail("CERT_ENCODE", "i2d_X509");
  Bytes out((size_t)n);
  uint8_t* p = out.data();
  i2d_X509(x, &p);
  return out;
}

PKeyPtr private_key(const Bytes& secret) {
  PKeyPtr k(EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, nullptr, secret.data(), secret.size()));
  if (!k) fail("BAD_KEY", "ed25519 private key");
  return k;
}

void set_name(X509_NAME* name, const std::string& cn) {
  if (X509_NAME_add_entry_by_txt(name, "O", MBSTRING_UTF8, (const unsigned char*)"OceanDiary", -1, -1, 0) != 1 ||
      X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_UTF8, (const unsigned char*)cn.c_str(), -1, -1, 0) != 1)
    fail("CERT_BUILD", "subject name");
}

void add_ext(X509* x, X509V3_CTX* ctx, int nid, const char* value) {
  ExtPtr e(X509V3_EXT_conf_nid(nullptr, ctx, nid, value));
  if (!e || X509_add_ext(x, e.get(), -1) != 1) fail("CERT_BUILD", std::string("extension ") + value);
}

X509Ptr new_cert(const Bytes& pub, const std::string& cn, const X509_NAME* issuer_name, const std::string& issuer_cn_fallback) {
  X509Ptr x(X509_new());
  if (!x || X509_set_version(x.get(), 2) != 1) fail("CERT_BUILD", "new cert");
  BnPtr serial(BN_new());
  if (!serial || BN_rand(serial.get(), 127, BN_RAND_TOP_ANY, BN_RAND_BOTTOM_ANY) != 1 ||
      !BN_to_ASN1_INTEGER(serial.get(), X509_get_serialNumber(x.get())))
    fail("CERT_BUILD", "serial");
  if (!X509_time_adj_ex(X509_getm_notBefore(x.get()), 0, 0, nullptr) ||
      !X509_time_adj_ex(X509_getm_notAfter(x.get()), kValidityDays, 0, nullptr))
    fail("CERT_BUILD", "validity");
  PKeyPtr pk(EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, nullptr, pub.data(), pub.size()));
  if (!pk || X509_set_pubkey(x.get(), pk.get()) != 1) fail("CERT_BUILD", "public key");
  set_name(X509_get_subject_name(x.get()), cn);
  if (issuer_name) {
    if (X509_set_issuer_name(x.get(), issuer_name) != 1) fail("CERT_BUILD", "issuer");
  } else {
    set_name(X509_get_issuer_name(x.get()), issuer_cn_fallback);
  }
  return x;
}
}  // namespace

std::string fingerprint(const Bytes& der) { return "sha256_" + sha256_hex(der); }

Bytes make_identity_ca(const Bytes& ca_secret, const std::string& cn) {
  Bytes pub = std::vector<uint8_t>();
  PKeyPtr sk = private_key(ca_secret);
  size_t n = 32;
  pub.resize(n);
  if (EVP_PKEY_get_raw_public_key(sk.get(), pub.data(), &n) != 1) fail("BAD_KEY", "ed25519 public");
  X509Ptr x = new_cert(pub, cn, nullptr, cn);
  X509V3_CTX ctx;
  X509V3_set_ctx(&ctx, x.get(), x.get(), nullptr, nullptr, 0);
  add_ext(x.get(), &ctx, NID_basic_constraints, "critical,CA:TRUE");
  add_ext(x.get(), &ctx, NID_key_usage, "critical,keyCertSign,cRLSign");
  add_ext(x.get(), &ctx, NID_subject_key_identifier, "hash");
  if (X509_sign(x.get(), sk.get(), nullptr) <= 0) fail("CERT_SIGN", "sign identity CA");
  return to_der(x.get());
}

Bytes make_device_cert(const Bytes& ca_secret, const Bytes& ca_der, const Bytes& device_pub, const std::string& cn) {
  X509Ptr ca = from_der(ca_der);
  PKeyPtr sk = private_key(ca_secret);
  X509Ptr x = new_cert(device_pub, cn, X509_get_subject_name(ca.get()), "");
  X509V3_CTX ctx;
  X509V3_set_ctx(&ctx, ca.get(), x.get(), nullptr, nullptr, 0);
  add_ext(x.get(), &ctx, NID_basic_constraints, "critical,CA:FALSE");
  add_ext(x.get(), &ctx, NID_key_usage, "critical,digitalSignature");
  add_ext(x.get(), &ctx, NID_ext_key_usage, "clientAuth");
  add_ext(x.get(), &ctx, NID_subject_key_identifier, "hash");
  add_ext(x.get(), &ctx, NID_authority_key_identifier, "keyid:always");
  if (X509_sign(x.get(), sk.get(), nullptr) <= 0) fail("CERT_SIGN", "sign device certificate");
  return to_der(x.get());
}

namespace {
int64_t asn1_to_unix(const ASN1_TIME* t) {
  std::tm tm{};
  if (ASN1_TIME_to_tm(t, &tm) != 1) fail("CERT_PARSE", "certificate time");
  return timegm64(tm);
}

std::string cn_of(X509_NAME* name) {
  char buf[256] = {0};
  if (X509_NAME_get_text_by_NID(name, NID_commonName, buf, sizeof buf) < 0) return "";
  return buf;
}
}  // namespace

Info parse(const Bytes& der) {
  X509Ptr x = from_der(der);
  Info i;
  i.der = der;
  i.fingerprint = fingerprint(der);
  i.subject_cn = cn_of(X509_get_subject_name(x.get()));
  i.issuer_cn = cn_of(X509_get_issuer_name(x.get()));
  i.not_before = asn1_to_unix(X509_get0_notBefore(x.get()));
  i.not_after = asn1_to_unix(X509_get0_notAfter(x.get()));
  i.is_ca = X509_check_ca(x.get()) > 0;
  EVP_PKEY* pk = X509_get0_pubkey(x.get());
  if (!pk || EVP_PKEY_id(pk) != EVP_PKEY_ED25519) throw Error("CERT_KEY_TYPE", "certificate key is not Ed25519");
  size_t n = 32;
  i.ed25519_pub.resize(n);
  if (EVP_PKEY_get_raw_public_key(pk, i.ed25519_pub.data(), &n) != 1) fail("CERT_PARSE", "raw public key");
  return i;
}

void verify_chain(const Bytes& device_der, const Bytes& ca_der, int64_t at) {
  X509Ptr ca = from_der(ca_der);
  X509Ptr dev = from_der(device_der);
  Info ca_info = parse(ca_der);
  Info dev_info = parse(device_der);
  if (!ca_info.is_ca) throw Error("CERT_NOT_CA", "identity CA certificate is not CA:TRUE");
  if (dev_info.is_ca) throw Error("CERT_DEVICE_IS_CA", "device certificate must be CA:FALSE");
  if (X509_verify(ca.get(), X509_get0_pubkey(ca.get())) != 1) {
    ERR_clear_error();
    throw Error("CERT_CA_SELF_SIGNATURE", "identity CA is not validly self-signed");
  }
  if (X509_check_issued(ca.get(), dev.get()) != X509_V_OK) throw Error("CERT_ISSUER_MISMATCH", "device certificate not issued by CA");
  if (X509_verify(dev.get(), X509_get0_pubkey(ca.get())) != 1) {
    ERR_clear_error();
    throw Error("CERT_DEVICE_SIGNATURE", "device certificate signature invalid");
  }
  for (const Info* i : {&ca_info, &dev_info})
    if (at < i->not_before || at > i->not_after) throw Error("CERT_EXPIRED", "certificate not valid at the given time");
}

}  // namespace od::cert
