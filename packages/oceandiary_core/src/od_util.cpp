#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <zlib.h>

#include <chrono>
#include <cstring>
#include <ctime>

#include "od_common.hpp"

namespace od {

Bytes to_bytes(const std::string& s) { return Bytes(s.begin(), s.end()); }
std::string to_str(const Bytes& b) { return std::string(b.begin(), b.end()); }

Bytes concat(std::initializer_list<const Bytes*> parts) {
  Bytes out;
  for (auto* p : parts) out.insert(out.end(), p->begin(), p->end());
  return out;
}

namespace {
const char kB64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const char kB64Url[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

std::string encode_with(const Bytes& b, const char* alphabet, bool pad) {
  std::string out;
  out.reserve((b.size() + 2) / 3 * 4);
  size_t i = 0;
  for (; i + 2 < b.size(); i += 3) {
    uint32_t v = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2];
    out += alphabet[(v >> 18) & 63];
    out += alphabet[(v >> 12) & 63];
    out += alphabet[(v >> 6) & 63];
    out += alphabet[v & 63];
  }
  if (i + 1 == b.size()) {
    uint32_t v = b[i] << 16;
    out += alphabet[(v >> 18) & 63];
    out += alphabet[(v >> 12) & 63];
    if (pad) out += "==";
  } else if (i + 2 == b.size()) {
    uint32_t v = (b[i] << 16) | (b[i + 1] << 8);
    out += alphabet[(v >> 18) & 63];
    out += alphabet[(v >> 12) & 63];
    out += alphabet[(v >> 6) & 63];
    if (pad) out += '=';
  }
  return out;
}
}  // namespace

std::string b64_encode(const Bytes& b) { return encode_with(b, kB64, true); }
std::string b64url_encode(const Bytes& b) { return encode_with(b, kB64Url, false); }

Bytes decode_with(const std::string& s, const char* alphabet) {
  int8_t rev[256];
  std::memset(rev, -1, sizeof rev);
  for (int i = 0; i < 64; ++i) rev[(uint8_t)alphabet[i]] = (int8_t)i;
  Bytes out;
  uint32_t acc = 0;
  int bits = 0;
  for (char c : s) {
    if (c == '=' || c == '\r' || c == '\n' || c == ' ') continue;
    int8_t v = rev[(uint8_t)c];
    if (v < 0) throw Error("BAD_BASE64", "invalid base64 character");
    acc = (acc << 6) | (uint32_t)v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.push_back((uint8_t)((acc >> bits) & 0xFF));
    }
  }
  return out;
}

Bytes b64_decode(const std::string& s) { return decode_with(s, kB64); }
Bytes b64url_decode(const std::string& s) { return decode_with(s, kB64Url); }

std::string hex_encode(const Bytes& b) {
  static const char* d = "0123456789abcdef";
  std::string s;
  s.reserve(b.size() * 2);
  for (uint8_t c : b) {
    s += d[c >> 4];
    s += d[c & 15];
  }
  return s;
}

Bytes random_bytes(size_t n) {
  Bytes b(n);
  if (n && RAND_bytes(b.data(), (int)n) != 1) throw Error("RNG_FAILED", "RAND_bytes failed");
  return b;
}

std::string random_hex(size_t nbytes) { return hex_encode(random_bytes(nbytes)); }

Bytes sha256(const Bytes& data) {
  Bytes out(32);
  unsigned int len = 0;
  if (EVP_Digest(data.data(), data.size(), out.data(), &len, EVP_sha256(), nullptr) != 1)
    throw Error("HASH_FAILED", "sha256 failed");
  return out;
}

std::string sha256_hex(const Bytes& data) { return hex_encode(sha256(data)); }
std::string sha256_hex(const std::string& data) { return sha256_hex(to_bytes(data)); }

int64_t now_unix() {
  return std::chrono::duration_cast<std::chrono::seconds>(std::chrono::system_clock::now().time_since_epoch()).count();
}

std::string rfc3339(int64_t t) {
  std::time_t tt = (std::time_t)t;
  std::tm tm{};
#ifdef _WIN32
  gmtime_s(&tm, &tt);
#else
  gmtime_r(&tt, &tm);
#endif
  char buf[32];
  std::strftime(buf, sizeof buf, "%Y-%m-%dT%H:%M:%SZ", &tm);
  return buf;
}

std::string rfc3339_now() { return rfc3339(now_unix()); }

std::string rfc2822(int64_t t) {
  std::time_t tt = (std::time_t)t;
  std::tm tm{};
#ifdef _WIN32
  gmtime_s(&tm, &tt);
#else
  gmtime_r(&tt, &tm);
#endif
  char buf[64];
  std::strftime(buf, sizeof buf, "%a, %d %b %Y %H:%M:%S +0000", &tm);
  return buf;
}

int64_t parse_rfc3339(const std::string& s) {
  std::tm tm{};
  if (std::sscanf(s.c_str(), "%d-%d-%dT%d:%d:%dZ", &tm.tm_year, &tm.tm_mon, &tm.tm_mday, &tm.tm_hour, &tm.tm_min,
                  &tm.tm_sec) != 6)
    throw Error("BAD_TIME", "invalid RFC3339 time");
  tm.tm_year -= 1900;
  tm.tm_mon -= 1;
  return timegm64(tm);
}

int64_t timegm64(std::tm tm) {
#ifdef _WIN32
  return (int64_t)_mkgmtime64(&tm);
#else
  return (int64_t)timegm(&tm);
#endif
}

void secure_zero(Bytes& b) {
  if (!b.empty()) OPENSSL_cleanse(b.data(), b.size());
}

Bytes deflate_bytes(const Bytes& data) {
  uLongf len = compressBound((uLong)data.size());
  Bytes out(len);
  if (compress2(out.data(), &len, data.data(), (uLong)data.size(), Z_BEST_COMPRESSION) != Z_OK)
    throw Error("COMPRESS_FAILED", "deflate failed");
  out.resize(len);
  return out;
}

Bytes inflate_bytes(const Bytes& data, size_t plain_size) {
  Bytes out(plain_size);
  uLongf len = (uLongf)plain_size;
  if (uncompress(out.data(), &len, data.data(), (uLong)data.size()) != Z_OK || len != plain_size)
    throw Error("DECOMPRESS_FAILED", "inflate failed or size mismatch");
  return out;
}

std::string uuid4() {
  Bytes b = random_bytes(16);
  b[6] = (uint8_t)((b[6] & 0x0F) | 0x40);
  b[8] = (uint8_t)((b[8] & 0x3F) | 0x80);
  std::string h = hex_encode(b);
  return h.substr(0, 8) + "-" + h.substr(8, 4) + "-" + h.substr(12, 4) + "-" + h.substr(16, 4) + "-" + h.substr(20);
}

}  // namespace od
