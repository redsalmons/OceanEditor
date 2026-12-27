#include "od_protocol.hpp"

#include <algorithm>
#include <cctype>

#include "od_cert.hpp"
#include "od_crypto.hpp"

namespace od::proto {

namespace {
const char* kAadOrder[] = {"VERSION", "ID", "REV", "TYPE", "CORR-ID", "SERIAL-NO", "CHUNK-ID", "CHUNK", "CHUNK-TOTAL"};
const char* kHeaderOrder[] = {"VERSION", "ID", "REV", "TYPE", "CORR-ID", "SERIAL-NO", "BASE-REV", "CHUNK-ID", "CHUNK", "CHUNK-TOTAL", "CHUNK-SHA256"};
const char kBinaryContentType[] = "application/octet-stream";

std::string lower(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return (char)std::tolower(c); });
  return s;
}
std::string trim(const std::string& s) {
  size_t a = s.find_first_not_of(" \t\r\n"), b = s.find_last_not_of(" \t\r\n");
  return a == std::string::npos ? "" : s.substr(a, b - a + 1);
}
}  // namespace

Message make_message(const std::string& from, const std::string& to, const std::string& type, const std::string& sender_serial,
                     const std::string& dairy_id, int64_t rev, const std::string& corr_id) {
  Message m;
  m.from = from;
  m.to = to;
  m.message_id = "<" + random_hex(16) + "@oceandiary>";
  m.date = rfc2822(now_unix());
  m.h["VERSION"] = "1";
  m.h["TYPE"] = type;
  m.h["SERIAL-NO"] = sender_serial;
  if (!dairy_id.empty()) {
    m.h["ID"] = dairy_id;
    m.h["REV"] = std::to_string(rev);
    m.subject = "[DAIRY] " + dairy_id + "-" + random_hex(3);
  } else {
    m.subject = "[DAIRY] " + type + "-" + random_hex(3);
  }
  if (!corr_id.empty()) m.h["CORR-ID"] = corr_id;
  return m;
}

// Serialises the shell into X-DAIRY-* headers + a raw payload body so the wire body is the (compressed-)encrypted
// bytes base64-encoded exactly once. ENTRIES (the DEK wrap table, already JSON) rides as a base64 header.
namespace {
Bytes shell_wire_body(const Message& m) {
  if (m.shell.at("alg").get<std::string>() == kAlgNone) return b64_decode(m.shell.at("payload").get<std::string>());
  Bytes out = b64_decode(m.shell.at("nonce").get<std::string>());
  Bytes ct = b64_decode((m.shell.contains("meta") ? m.shell.at("meta") : m.shell.at("payload")).get<std::string>());
  out.insert(out.end(), ct.begin(), ct.end());
  return out;
}
}  // namespace

std::string to_rfc822(const Message& m) {
  std::string out;
  auto line = [&](const std::string& k, const std::string& v) {
    if (v.find_first_of("\r\n") != std::string::npos) throw Error("BAD_MAIL", "multiline inner field");
    out += k + ": " + v + "\r\n";
  };
  line("From", m.from);
  line("To", m.to);
  line("Subject", m.subject);
  line("Date", m.date);
  line("Message-ID", m.message_id);
  line("MIME-Version", "1.0");
  line("Content-Type", kBinaryContentType);
  line("Content-Transfer-Encoding", "base64");
  for (const char* k : kHeaderOrder) {
    auto it = m.h.find(k);
    if (it != m.h.end()) line(std::string("X-DAIRY-") + k, it->second);
  }
  Bytes body = m.binary() ? m.body : shell_wire_body(m);
  if (!m.binary()) {
    line("X-DAIRY-V", std::to_string(m.shell.at("v").get<int>()));
    line("X-DAIRY-ALG", m.shell.at("alg").get<std::string>());
    if (m.shell.contains("zip")) line("X-DAIRY-ZIP", m.shell.at("zip").get<std::string>());
    if (m.shell.contains("plain_size")) line("X-DAIRY-PLAIN-SIZE", std::to_string(m.shell.at("plain_size").get<int64_t>()));
    if (m.shell.contains("entries")) line("X-DAIRY-ENTRIES", b64_encode(to_bytes(m.shell.at("entries").dump())));
    line("X-DAIRY-SIG", m.shell.at("sig").get<std::string>());
  }
  out += "\r\n";
  std::string wire = b64_encode(body);
  for (size_t i = 0; i < wire.size(); i += 76) out += wire.substr(i, 76) + "\r\n";
  if (out.size() > kMaxMailBytes) throw Error("MAIL_TOO_LARGE", "mail exceeds 5 MiB");
  return out;
}

Message from_rfc822(const std::string& raw, bool stored_legacy_shell) {
  size_t sep = raw.find("\r\n\r\n");
  size_t sep_len = 4;
  if (sep == std::string::npos) {
    sep = raw.find("\n\n");
    sep_len = 2;
  }
  if (sep == std::string::npos) throw Error("BAD_MAIL", "missing header/body separator");
  std::map<std::string, std::string> hdr;
  std::string head = raw.substr(0, sep), cur_key;
  size_t pos = 0;
  while (pos <= head.size()) {
    size_t nl = head.find('\n', pos);
    std::string ln = head.substr(pos, nl == std::string::npos ? std::string::npos : nl - pos);
    if (!ln.empty() && ln.back() == '\r') ln.pop_back();
    pos = nl == std::string::npos ? head.size() + 1 : nl + 1;
    if (ln.empty()) continue;
    if (ln[0] == ' ' || ln[0] == '\t') {
      hdr[cur_key] += " " + trim(ln);
      continue;
    }
    size_t c = ln.find(':');
    if (c == std::string::npos) throw Error("BAD_MAIL", "malformed header line");
    cur_key = lower(ln.substr(0, c));
    hdr[cur_key] = trim(ln.substr(c + 1));
  }
  Message m;
  m.from = hdr["from"];
  m.to = hdr["to"];
  m.subject = hdr["subject"];
  m.date = hdr["date"];
  m.message_id = hdr["message-id"];
  for (const char* k : kHeaderOrder) {
    auto it = hdr.find(lower(std::string("X-DAIRY-") + k));
    if (it != hdr.end()) m.h[k] = it->second;
  }
  if (!m.h.count("TYPE")) throw Error("BAD_MAIL", "missing X-DAIRY-TYPE");
  if (m.message_id.empty()) throw Error("BAD_MAIL", "missing Message-ID");
  Bytes body = b64_decode(raw.substr(sep + sep_len));
  if (m.binary()) {
    m.body = std::move(body);
    return m;
  }
  auto sh = [&](const char* k) -> std::string {
    auto it = hdr.find(lower(std::string("X-DAIRY-") + k));
    return it == hdr.end() ? "" : it->second;
  };
  const std::string alg = sh("ALG");
  if (alg.empty() && stored_legacy_shell && hdr["content-type"].find("application/vnd.oceandiary+json") == 0) {
    m.shell = json::parse(to_str(body));
    return m;
  }
  if (alg.empty()) throw Error("BAD_MAIL", "missing X-DAIRY-ALG");
  const std::string v = sh("V");
  if (alg == kAlgNone) {
    m.shell = {{"v", v.empty() ? 1 : std::stoi(v)}, {"alg", kAlgNone}, {"nonce", ""},
               {"payload", b64_encode(body)}, {"sig", sh("SIG")}};
    return m;
  }
  if (body.size() < crypto::kXNonceLen + crypto::kTagLen) throw Error("BAD_MAIL", "encrypted body too short");
  const Bytes ct(body.begin() + crypto::kXNonceLen, body.end());
  if (sh("ENTRIES").empty()) {
    m.shell = {{"v", v.empty() ? 1 : std::stoi(v)}, {"alg", alg}, {"nonce", b64_encode(Bytes(body.begin(), body.begin() + crypto::kXNonceLen))},
               {"payload", b64_encode(ct)}, {"sig", sh("SIG")}};
  } else {
    m.shell = {{"v", v.empty() ? 1 : std::stoi(v)}, {"entries", json::parse(to_str(b64_decode(sh("ENTRIES"))))},
               {"alg", alg}, {"zip", sh("ZIP")}, {"plain_size", std::stoll(sh("PLAIN-SIZE"))},
               {"nonce", b64_encode(Bytes(body.begin(), body.begin() + crypto::kXNonceLen))}, {"meta", b64_encode(ct)},
               {"sig", sh("SIG")}};
  }
  return m;
}

Bytes aad(const Message& m) {
  std::string s = "OD1\n";
  for (const char* k : kAadOrder) {
    auto it = m.h.find(k);
    if (it != m.h.end()) s += std::string(k) + ":" + it->second + "\n";
  }
  return to_bytes(s);
}

Bytes signing_input(const Message& m) {
  Bytes a = aad(m);
  std::string tail = "v=" + std::to_string(m.shell.at("v").get<int>()) + "\nalg=" + m.shell.at("alg").get<std::string>() +
                     "\nnonce=" + m.shell.at("nonce").get<std::string>() + "\n";
  if (m.shell.contains("meta"))
    tail += "zip=" + m.shell.at("zip").get<std::string>() + "\nplain_size=" + std::to_string(m.shell.at("plain_size").get<int64_t>()) +
            "\nmeta=" + m.shell.at("meta").get<std::string>() +
            "\nentries=" + m.shell.at("entries").dump() + "\n";
  else
    tail += "payload=" + m.shell.at("payload").get<std::string>() + "\n";
  Bytes head = to_bytes("OD1-SIG\n"), t = to_bytes(tail);
  return concat({&head, &a, &t});
}

void sign(Message& m, const Bytes& dev_secret) {
  m.shell["sig"] = b64_encode(crypto::ed25519_sign(dev_secret, signing_input(m)));
}

bool verify_signature(const Message& m, const Bytes& dev_pub) {
  return crypto::ed25519_verify(dev_pub, signing_input(m), b64_decode(m.shell.at("sig").get<std::string>()));
}

void seal_payload(Message& m, const Bytes& dek, const json& plaintext) {
  Bytes nonce = random_bytes(crypto::kXNonceLen);
  Bytes ct = crypto::xchacha_seal(dek, nonce, aad(m), to_bytes(plaintext.dump()));
  m.shell = {{"v", 1}, {"alg", kAlgXChaCha}, {"nonce", b64_encode(nonce)}, {"payload", b64_encode(ct)}, {"sig", ""}};
}

json open_payload(const Message& m, const Bytes& dek) {
  if (m.shell.at("alg").get<std::string>() != kAlgXChaCha) throw Error("BAD_ALG", "unexpected payload algorithm");
  Bytes pt = crypto::xchacha_open(dek, b64_decode(m.shell.at("nonce").get<std::string>()), aad(m),
                                  b64_decode(m.shell.at("payload").get<std::string>()));
  return json::parse(to_str(pt));
}

void plain_payload(Message& m, const json& payload) {
  m.shell = {{"v", 1}, {"alg", kAlgNone}, {"nonce", ""}, {"payload", b64_encode(to_bytes(payload.dump()))}, {"sig", ""}};
}

json read_plain_payload(const Message& m) {
  if (m.shell.at("alg").get<std::string>() != kAlgNone) throw Error("BAD_ALG", "expected unencrypted payload");
  return json::parse(to_str(b64_decode(m.shell.at("payload").get<std::string>())));
}

namespace {
// Compresses only when it actually shrinks the data.
std::pair<Bytes, std::string> maybe_deflate(const Bytes& plain) {
  Bytes z = plain.empty() ? Bytes{} : deflate_bytes(plain);
  if (!plain.empty() && z.size() < plain.size()) return {std::move(z), kZipDeflate};
  return {plain, kZipNone};
}

Bytes maybe_inflate(const Bytes& data, const std::string& zip, size_t plain_size) {
  if (plain_size > 4 * kMaxMailBytes) throw Error("BAD_SIZE", "declared plaintext size is implausible");
  if (zip == kZipDeflate) return inflate_bytes(data, plain_size);
  if (zip != kZipNone) throw Error("BAD_ZIP", "unknown compression: " + zip);
  if (data.size() != plain_size) throw Error("CHUNK_HASH_MISMATCH", "plaintext size mismatch");
  return data;
}
}  // namespace

std::string seal_chunk(Message& m, const Bytes& dek, const Bytes& plain) {
  auto [data, zip] = maybe_deflate(plain);
  Bytes nonce = random_bytes(crypto::kXNonceLen);
  Bytes ct = crypto::xchacha_seal(dek, nonce, aad(m), data);
  m.body = concat({&nonce, &ct});
  return zip;
}

Bytes open_chunk(const Message& m, const Bytes& dek, const std::string& zip, size_t plain_size) {
  if (m.body.size() < crypto::kXNonceLen + crypto::kTagLen) throw Error("BAD_CHUNK", "body mail too short");
  Bytes nonce(m.body.begin(), m.body.begin() + crypto::kXNonceLen), ct(m.body.begin() + crypto::kXNonceLen, m.body.end());
  return maybe_inflate(crypto::xchacha_open(dek, nonce, aad(m), ct), zip, plain_size);
}

void seal_envelope(Message& m, const Bytes& dek, const json& meta, const json& entries) {
  Bytes plain = to_bytes(meta.dump());
  if (plain.size() > 4 * kMaxMailBytes) throw Error("MAIL_TOO_LARGE", "diary exceeds uncompressed payload limit");
  auto [data, zip] = maybe_deflate(plain);
  Bytes nonce = random_bytes(crypto::kXNonceLen);
  Bytes ct = crypto::xchacha_seal(dek, nonce, aad(m), data);
  m.shell = {{"v", 1}, {"entries", entries}, {"alg", kAlgXChaCha}, {"zip", zip}, {"plain_size", (int64_t)plain.size()},
             {"nonce", b64_encode(nonce)}, {"meta", b64_encode(ct)}, {"sig", ""}};
}

json open_envelope_meta(const Message& m, const Bytes& dek) {
  if (m.shell.at("alg").get<std::string>() != kAlgXChaCha) throw Error("BAD_ALG", "unexpected envelope algorithm");
  Bytes data = crypto::xchacha_open(dek, b64_decode(m.shell.at("nonce").get<std::string>()), aad(m),
                                    b64_decode(m.shell.at("meta").get<std::string>()));
  return json::parse(to_str(maybe_inflate(data, m.shell.at("zip"), m.shell.at("plain_size").get<size_t>())));
}

namespace {
std::string dek_info(const std::string& dairy_id, int64_t rev, const std::string& corr_id, const std::string& sender,
                     const std::string& target) {
  return "OD1-DEK\n" + dairy_id + "\n" + std::to_string(rev) + "\n" + corr_id + "\n" + sender + "\n" + target;
}
}  // namespace

json wrap_dek_entry(const Bytes& dek, const Bytes& target_enc_pub, const std::string& target_serial, const std::string& dairy_id,
                    int64_t rev, const std::string& corr_id, const std::string& sender_serial) {
  std::string info = dek_info(dairy_id, rev, corr_id, sender_serial, target_serial);
  auto sealed = crypto::hpke_seal(target_enc_pub, to_bytes(info), {}, dek);
  return {{"target_serial_no", target_serial},
          {"alg", kAlgHpke},
          {"enc", b64_encode(sealed.enc)},
          {"wrapped_dek", b64_encode(sealed.ct)},
          {"info", info}};
}

Bytes unwrap_dek_entry(const json& entry, const Bytes& enc_secret, const std::string& dairy_id, int64_t rev,
                       const std::string& corr_id, const std::string& sender_serial) {
  std::string target = entry.at("target_serial_no");
  std::string expected = dek_info(dairy_id, rev, corr_id, sender_serial, target);
  if (entry.at("info").get<std::string>() != expected) throw Error("ENVELOPE_INFO_MISMATCH", "envelope info does not match message");
  if (entry.at("alg").get<std::string>() != kAlgHpke) throw Error("BAD_ALG", "unexpected envelope algorithm");
  return crypto::hpke_open(enc_secret, b64_decode(entry.at("enc")), to_bytes(expected), {}, b64_decode(entry.at("wrapped_dek")));
}

json make_pubkey_announce(const Identity& id, const json& endorsements) {
  cert::Info dev = cert::parse(id.dev_cert);
  return {{"v", 1},
          {"serial_no", id.serial_no()},
          {"account_id", id.account_id},
          {"device_name", id.device_name},
          {"device_cert", {{"format", "x509-der-base64"}, {"der", b64_encode(id.dev_cert)}, {"cert_fp", id.cert_fp()},
                           {"not_before", rfc3339(dev.not_before)}, {"not_after", rfc3339(dev.not_after)}}},
          {"ca_certs", json::array({{{"role", "identity_ca"}, {"format", "x509-der-base64"}, {"der", b64_encode(id.ca_cert)},
                                     {"cert_fp", id.serial_no()}}})},
          {"enc_pk", "x25519_" + b64url_encode(id.enc_pub)},
          {"issued_at", rfc3339_now()},
          {"endorsements", endorsements}};
}

DeviceRecord parse_pubkey_announce(const json& p, int64_t at) {
  DeviceRecord r;
  r.serial_no = p.at("serial_no");
  r.account_id = p.at("account_id");
  r.device_name = p.at("device_name");
  r.dev_cert = b64_decode(p.at("device_cert").at("der"));
  r.ca_cert = b64_decode(p.at("ca_certs").at(0).at("der"));
  r.cert_fp = p.at("device_cert").at("cert_fp");
  if (cert::fingerprint(r.ca_cert) != r.serial_no) throw Error("SERIAL_NO_MISMATCH", "serial_no is not the identity CA fingerprint");
  if (cert::fingerprint(r.dev_cert) != r.cert_fp) throw Error("CERT_FP_MISMATCH", "cert_fp does not match device certificate");
  cert::verify_chain(r.dev_cert, r.ca_cert, at);
  r.dev_pub = cert::parse(r.dev_cert).ed25519_pub;
  std::string enc = p.at("enc_pk");
  const std::string prefix = "x25519_";
  if (enc.compare(0, prefix.size(), prefix) != 0) throw Error("BAD_KEY", "enc_pk must be x25519_<base64url>");
  std::string b = enc.substr(prefix.size());
  std::replace(b.begin(), b.end(), '-', '+');
  std::replace(b.begin(), b.end(), '_', '/');
  r.enc_pub = b64_decode(b);
  if (r.enc_pub.size() != 32) throw Error("BAD_KEY", "x25519 public key must be 32 bytes");
  r.endorsements = p.value("endorsements", json::array());
  return r;
}

namespace {
Bytes endorsement_input(const std::string& serial, const std::string& cert_fp, const std::string& enc_pk) {
  return to_bytes("OD1-ENDORSE\n" + serial + "\n" + cert_fp + "\n" + enc_pk);
}
}  // namespace

json make_endorsement(const Identity& endorser, const DeviceRecord& t) {
  std::string enc_pk = b64_encode(t.enc_pub);
  return {{"target_serial_no", t.serial_no},
          {"target_cert_fp", t.cert_fp},
          {"target_enc_pk", enc_pk},
          {"by_serial_no", endorser.serial_no()},
          {"sig", b64_encode(crypto::ed25519_sign(endorser.dev_secret, endorsement_input(t.serial_no, t.cert_fp, enc_pk)))}};
}

bool verify_endorsement(const json& e, const Bytes& endorser_dev_pub) {
  return crypto::ed25519_verify(
      endorser_dev_pub, endorsement_input(e.at("target_serial_no"), e.at("target_cert_fp"), e.at("target_enc_pk")),
      b64_decode(e.at("sig").get<std::string>()));
}

}  // namespace od::proto
