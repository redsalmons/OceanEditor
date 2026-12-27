#include "od_wire.hpp"

#include <algorithm>
#include <cctype>
#include <set>

#include "od_crypto.hpp"

namespace od::wire {
namespace {
constexpr uint8_t version = 1;
constexpr size_t key_len = crypto::kKeyLen, slot_len = key_len + key_len + crypto::kTagLen;

void require(bool condition, const char* message) {
  if (!condition) throw Error("BAD_WIRE", message);
}

void append(Bytes& dst, const Bytes& src) { dst.insert(dst.end(), src.begin(), src.end()); }
Bytes slice(const Bytes& b, size_t pos, size_t len) { return Bytes(b.begin() + pos, b.begin() + pos + len); }
struct TemporaryKey {
  Bytes value;
  ~TemporaryKey() { secure_zero(value); }
};

std::string lower(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return s;
}
std::string trim(const std::string& s) {
  auto p = s.find_first_not_of(" \t");
  return p == std::string::npos ? "" : s.substr(p, s.find_last_not_of(" \t") - p + 1);
}
void check_size(size_t n) {
  if (n > proto::kMaxMailBytes) throw Error("MAIL_TOO_LARGE", "outer mail exceeds 5 MiB");
}
size_t encoded_size(size_t n) {
  size_t chars = ((n + 2) / 3) * 4;
  return chars + ((chars + 75) / 76) * 2;
}
}  // namespace

static Bytes hello_binding(const Bytes& signing, const Bytes& encryption) {
  require(signing.size() == key_len && encryption.size() == key_len, "bad discovery keys");
  Bytes body{version};
  append(body, signing);
  append(body, encryption);
  return body;
}

std::string pairing_fingerprint(const Bytes& signing, const Bytes& encryption) {
  Bytes domain = to_bytes("OceanDiary/hello\n"), binding = hello_binding(signing, encryption);
  return sha256_hex(concat({&domain, &binding}));
}

const char* route_name(Kind kind) {
  return kind == Kind::hello ? "hello" : kind == Kind::approve ? "approve" : "sealed";
}

Packet make_hello(const Identity& id) {
  Bytes body = hello_binding(crypto::ed25519_public_from_secret(id.dev_secret), id.enc_pub);
  Bytes domain = to_bytes("OceanDiary/hello\n");
  append(body, crypto::ed25519_sign(id.dev_secret, concat({&domain, &body})));
  return {Kind::hello, std::move(body)};
}

PeerKeys verify_hello(const Packet& packet) {
  const auto& b = packet.body;
  require(packet.kind == Kind::hello && b.size() == 129 && b[0] == version, "invalid hello");
  Bytes binding = slice(b, 0, 65), signing = slice(b, 1, key_len), domain = to_bytes("OceanDiary/hello\n");
  require(crypto::ed25519_verify(signing, concat({&domain, &binding}), slice(b, 65, 64)), "invalid hello signature");
  return {signing, slice(b, 33, key_len), sha256_hex(concat({&domain, &binding}))};
}

// Frame the signed fields separately from the raw payload, not an already Base64-encoded RFC 822 mail.
Bytes pack_message(const proto::Message& m) {
  json shell = m.shell;
  Bytes data;
  if (m.binary()) {
    data = m.body;
  } else {
    const char* field = shell.contains("meta") ? "meta" : "payload";
    data = b64_decode(shell.at(field).get<std::string>());
    shell.erase(field);
  }
  const std::string header = json{{"id", m.message_id}, {"h", m.h}, {"shell", std::move(shell)}}.dump();
  check_size(4 + header.size() + data.size());
  uint32_t n = static_cast<uint32_t>(header.size());
  Bytes payload{uint8_t(n >> 24), uint8_t(n >> 16), uint8_t(n >> 8), uint8_t(n)};
  payload.insert(payload.end(), header.begin(), header.end());
  append(payload, data);
  return payload;
}

proto::Message unpack_message(const Bytes& payload) {
  check_size(payload.size());
  require(payload.size() >= 4, "missing inner header length");
  uint32_t n = 0;
  for (size_t i = 0; i < 4; ++i) n = (n << 8) | payload[i];
  require(n <= payload.size() - 4, "truncated inner header");
  auto start = payload.begin() + 4, end = start + n;
  json header = json::parse(start, end);
  proto::Message m;
  m.message_id = header.at("id").get<std::string>();
  m.h = header.at("h").get<decltype(m.h)>();
  require(!m.message_id.empty() && m.h.count("TYPE"), "missing inner identity");
  m.shell = header.at("shell");
  Bytes data(end, payload.end());
  if (m.binary()) m.body = std::move(data);
  else m.shell[m.shell.contains("entries") ? "meta" : "payload"] = b64_encode(data);
  return m;
}

Packet seal(const Bytes& payload, const std::vector<Bytes>& recipients, Bytes* content_key, const Bytes* retry_key) {
  require(!recipients.empty() && recipients.size() <= kMaxRecipients, "invalid recipient count");
  check_size(payload.size());
  check_size(encoded_size(2 + crypto::kXNonceLen + recipients.size() * slot_len + payload.size() + crypto::kTagLen));
  Bytes header{version, static_cast<uint8_t>(recipients.size())}, nonce = random_bytes(crypto::kXNonceLen);
  append(header, nonce);
  const Bytes context = header, info = to_bytes("OceanDiary/sealed/key\n"), domain = to_bytes("OceanDiary/sealed/body\n");
  TemporaryKey key{retry_key ? *retry_key : random_bytes(key_len)};
  std::set<Bytes> seen;
  for (const auto& recipient : recipients) {
    require(recipient.size() == key_len && seen.insert(recipient).second, "invalid or duplicate recipient key");
    auto slot = crypto::hpke_seal(recipient, info, context, key.value);
    append(header, slot.enc);
    append(header, slot.ct);
  }
  append(header, crypto::xchacha_seal(key.value, nonce, concat({&domain, &header}), payload));
  if (content_key) *content_key = key.value;
  return {Kind::sealed, std::move(header)};
}

static size_t sealed_header_size(const Packet& packet) {
  const Bytes& b = packet.body;
  constexpr size_t prefix = 2 + crypto::kXNonceLen;
  check_size(b.size());
  require(packet.kind == Kind::sealed && b.size() >= prefix && b[0] == version, "invalid sealed packet");
  const size_t count = b[1], end = prefix + count * slot_len;
  require(count && count <= kMaxRecipients && b.size() >= end + crypto::kTagLen, "invalid sealed length");
  return end;
}

Bytes open_with_key(const Packet& packet, const Bytes& key) {
  const auto end = sealed_header_size(packet);
  const auto& b = packet.body;
  Bytes domain = to_bytes("OceanDiary/sealed/body\n"), header = slice(b, 0, end);
  return crypto::xchacha_open(key, slice(b, 2, crypto::kXNonceLen), concat({&domain, &header}), slice(b, end, b.size() - end));
}

std::optional<Bytes> open(const Packet& packet, const Bytes& recipient_secret, Bytes* content_key) {
  const auto& b = packet.body;
  const size_t prefix = 2 + crypto::kXNonceLen, end = sealed_header_size(packet);
  const Bytes context = slice(b, 0, prefix), info = to_bytes("OceanDiary/sealed/key\n");
  for (size_t p = prefix; p < end; p += slot_len) {
    TemporaryKey key;
    try {
      key.value = crypto::hpke_open(recipient_secret, slice(b, p, key_len), info, context,
                                    slice(b, p + key_len, slot_len - key_len));
    } catch (const Error& e) {
      if (e.code == "HPKE_AUTH_FAILED") continue;
      throw;
    }
    auto plain = open_with_key(packet, key.value);
    if (content_key) *content_key = key.value;
    return plain;
  }
  return std::nullopt;
}

std::string write_mail(const Packet& packet, const std::string& from, const std::string& to, std::string* emitted_id,
                       const std::string& fixed_id) {
  for (const auto* s : {&from, &to})
    require(!s->empty() && s->find_first_of("\r\n") == std::string::npos, "invalid mail address");
  const std::string token = fixed_id.empty() ? random_hex(16) : fixed_id;
  require(token.size() == 32 && token.find_first_not_of("0123456789abcdef") == std::string::npos, "invalid mail token");
  std::string raw = "From: " + from + "\r\nTo: " + to + "\r\nSubject: Sync\r\nDate: " + rfc2822(now_unix()) +
                    "\r\nMessage-ID: <" + token + "@oceandiary>\r\nMIME-Version: 1.0\r\n"
                    "Content-Type: text/plain; charset=us-ascii\r\nContent-Transfer-Encoding: 7bit\r\n"
                    "X-DAIRY-MSG: " + route_name(packet.kind) + "\r\nX-MSG-ID: " + token + "\r\n\r\n";
  check_size(packet.body.size());
  check_size(raw.size() + encoded_size(packet.body.size()));
  auto text = b64_encode(packet.body);
  for (size_t i = 0; i < text.size(); i += 76) raw.append(text, i, 76).append("\r\n");
  if (emitted_id) *emitted_id = token;
  return raw;
}

size_t sealed_mail_size(size_t payload_size, size_t recipients, const std::string& address) {
  return write_mail({Kind::sealed, {}}, address, address).size() +
         encoded_size(2 + crypto::kXNonceLen + recipients * slot_len + payload_size + crypto::kTagLen);
}

// Exchange re-encodes delivered text bodies to quoted-printable; decode =XX escapes and
// soft line breaks back to the base64 the sender emitted.
std::string qp_decode(const std::string& s) {
  std::string out;
  out.reserve(s.size());
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] != '=') {
      out.push_back(s[i]);
      continue;
    }
    if (i + 1 < s.size() && s[i + 1] == '\n') {
      ++i;
      continue;
    }
    if (i + 2 < s.size() && s[i + 1] == '\r' && s[i + 2] == '\n') {
      i += 2;
      continue;
    }
    require(i + 2 < s.size() && isxdigit((unsigned char)s[i + 1]) && isxdigit((unsigned char)s[i + 2]),
            "bad quoted-printable escape");
    out.push_back((char)std::stoi(s.substr(i + 1, 2), nullptr, 16));
    i += 2;
  }
  return out;
}

Packet read_mail(const std::string& raw, std::string* msg_id) {
  check_size(raw.size());
  size_t pos = 0;
  std::string route, encoding, mime, last;
  std::set<std::string> fields;
  for (;;) {
    const auto nl = raw.find('\n', pos);
    require(nl != std::string::npos, "missing MIME separator");
    auto line = raw.substr(pos, nl - pos);
    if (!line.empty() && line.back() == '\r') line.pop_back();
    pos = nl + 1;
    if (line.empty()) break;
    if (line.front() == ' ' || line.front() == '\t') {
      require(!fields.count(last), "folded protocol header");
      continue;
    }
    auto sep = line.find(':');
    require(sep != std::string::npos, "invalid MIME header");
    last = lower(line.substr(0, sep));
    if (last != "x-dairy-msg" && last != "x-msg-id" && last != "content-transfer-encoding" && last != "content-type" &&
        last != "message-id") {
      require(last.rfind("x-dairy-", 0) != 0, "unexpected protocol header");
      continue;
    }
    require(fields.insert(last).second, "duplicate protocol header");
    auto value = trim(line.substr(sep + 1));
    if (last == "x-dairy-msg") route = value;
    else if (last == "x-msg-id") {
      if (msg_id) *msg_id = value;
    } else if (last == "content-type") mime = lower(value);
    else if (last == "content-transfer-encoding") encoding = lower(value);
  }
  const auto semi = mime.find(';');
  const auto media = trim(semi == std::string::npos ? mime : mime.substr(0, semi));
  const bool qp = encoding == "quoted-printable";
  require((route == "hello" || route == "sealed" || route == "approve") && media == "text/plain" &&
              (qp || encoding == "7bit" || encoding == "8bit" || encoding == "binary" || encoding == "base64"),
          "unsupported outer mail");
  // Exchange rewrites the transfer encoding — quoted-printable or an extra base64 layer —
  // so decode the declared CTE back to the base64 text the sender emitted first.
  const std::string payload =
      qp ? qp_decode(raw.substr(pos))
         : encoding == "base64" ? to_str(b64_decode(raw.substr(pos))) : raw.substr(pos);
  return {route == "hello" ? Kind::hello : route == "approve" ? Kind::approve : Kind::sealed, b64_decode(payload)};
}
}  // namespace od::wire
