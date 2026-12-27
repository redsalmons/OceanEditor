// License credential handling (see OceanDiary_收费与授权方案.md §7).
//
// A license is a signed code "ODL1.<b64url payload>.<b64url Ed25519 signature>"; the signature covers the payload
// segment text. The payload is {"product":"pro","id":"<license id>","emails":[<sync mailbox>, ...]}. Codes are
// issued by the license server (OceanDiaryLcServer); verification is fully offline against the compiled-in public
// key. The record lives in the meta table and keeps the code itself, which is sent back to the server to bind
// another mailbox.
//
// Gate: od_use_mail_transport requires a stored license and the account address must be one of its bound sync
// mailboxes.
#include "od_engine.hpp"

#include <algorithm>
#include <cctype>

#include "od_crypto.hpp"

namespace od {

namespace {
// Compiled-in license verify key (Ed25519 raw 32-byte public key, base64): the public half of the license
// server's signing key (OceanDiaryLcServer, `python -m lcserver.keygen`). Tests inject their own key via
// EngineOptions::license_pub.
const char kLicensePubB64[] = "z1qTLrwopxaRQ6acNdjkmYb/E6/dC41Un18QlZQazvU=";

constexpr char kMetaKey[] = "license";
constexpr char kPrefix[] = "ODL1.";
constexpr size_t kSigLen = 64;

Bytes pub_key(const Bytes& override_key) {
  if (!override_key.empty()) return override_key;
  if (kLicensePubB64[0] == '\0') return {};
  return b64_decode(kLicensePubB64);
}

std::string trim(std::string s) {
  const auto ws = [](char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n'; };
  while (!s.empty() && ws(s.front())) s.erase(s.begin());
  while (!s.empty() && ws(s.back())) s.pop_back();
  return s;
}

std::string lower(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return (char)std::tolower(c); });
  return s;
}

json stored_license(const std::string& raw) {
  if (raw.empty()) return json();
  const json lic = json::parse(raw, nullptr, false);
  return lic.is_object() && lic.value("product", "") == "pro" ? lic : json();
}

std::vector<std::string> read_emails(const json& lic) {
  std::vector<std::string> out;
  if (const json& e = lic.value("emails", json::array()); e.is_array())
    for (const json& v : e) if (v.is_string()) out.push_back(lower(v.get<std::string>()));
  return out;
}

[[noreturn]] void bad_code(const char* what) { throw Error("LICENSE_BAD", what); }
}  // namespace

json Engine::license_status() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  const json lic = stored_license(meta_get(kMetaKey));
  if (lic.is_null()) return {{"pro", false}};
  json out = lic;
  out["pro"] = true;
  return out;
}

json Engine::license_apply(const std::string& code) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  const std::string c = trim(code);
  if (c.compare(0, sizeof(kPrefix) - 1, kPrefix) != 0) bad_code("not an ODL1 license code");
  const size_t dot = c.rfind('.');
  if (dot == std::string::npos || dot == sizeof(kPrefix) - 1) bad_code("malformed license code");
  const std::string payload_seg = c.substr(sizeof(kPrefix) - 1, dot - (sizeof(kPrefix) - 1));
  Bytes sig;
  try {
    sig = b64url_decode(c.substr(dot + 1));
  } catch (const Error&) {
    bad_code("malformed license signature");
  }
  if (sig.size() != kSigLen) bad_code("malformed license signature");
  const Bytes pub = pub_key(opt_.license_pub);
  if (pub.size() != crypto::kKeyLen) throw Error("LICENSE_UNAVAILABLE", "no license verify key is compiled in");
  if (!crypto::ed25519_verify(pub, to_bytes(payload_seg), sig)) bad_code("license signature does not verify");

  json payload;
  try {
    payload = json::parse(to_str(b64url_decode(payload_seg)));
  } catch (const std::exception&) {
    bad_code("malformed license payload");
  }
  if (!payload.is_object()) bad_code("malformed license payload");
  if (payload.value("product", "") != "pro") bad_code("unsupported license product");
  const json& emails = payload["emails"];
  if (!emails.is_array() || emails.empty()) bad_code("license needs a bound mailbox");
  json bound = json::array();
  for (const json& e : emails) {
    if (!e.is_string()) bad_code("malformed bound mailbox");
    const std::string addr = lower(trim(e.get<std::string>()));
    if (addr.find('@') == std::string::npos) bad_code("malformed bound mailbox");
    bound.push_back(addr);
  }

  const json lic = {{"product", "pro"}, {"id", payload.value("id", std::string())}, {"emails", bound},
                    {"issued", payload.value("issued", 0)}, {"code", c}};
  meta_set(kMetaKey, lic.dump());
  return license_status();
}

void Engine::license_check_mail(const std::string& address) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  const json lic = stored_license(meta_get(kMetaKey));
  if (lic.is_null()) throw Error("PRO_REQUIRED", "mail sync requires the Pro upgrade");
  const std::string addr = lower(trim(address));
  const auto bound = read_emails(lic);
  if (std::find(bound.begin(), bound.end(), addr) == bound.end())
    throw Error("LICENSE_EMAIL", "this license is bound to different sync mailboxes");
}

}  // namespace od
