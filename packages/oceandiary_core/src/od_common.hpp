#pragma once
#include <cstdint>
#include <ctime>
#include <stdexcept>
#include <string>
#include <vector>

#include "third_party/nlohmann/json.hpp"

namespace od {

using Bytes = std::vector<uint8_t>;
using json = nlohmann::json;

struct Error : std::runtime_error {
  std::string code;
  Error(std::string c, const std::string& m) : std::runtime_error(m), code(std::move(c)) {}
};

Bytes to_bytes(const std::string& s);
std::string to_str(const Bytes& b);
Bytes concat(std::initializer_list<const Bytes*> parts);

std::string b64_encode(const Bytes& b);
Bytes b64_decode(const std::string& s);
std::string b64url_encode(const Bytes& b);
Bytes b64url_decode(const std::string& s);
std::string hex_encode(const Bytes& b);

Bytes random_bytes(size_t n);
std::string random_hex(size_t nbytes);

Bytes sha256(const Bytes& data);
std::string sha256_hex(const Bytes& data);
std::string sha256_hex(const std::string& data);

int64_t now_unix();
std::string rfc3339(int64_t unix_seconds);
std::string rfc3339_now();
std::string rfc2822(int64_t unix_seconds);
int64_t parse_rfc3339(const std::string& s);
int64_t timegm64(std::tm tm);

void secure_zero(Bytes& b);

// zlib deflate / inflate. inflate_bytes requires the exact plaintext size (from the signed envelope manifest).
Bytes deflate_bytes(const Bytes& data);
Bytes inflate_bytes(const Bytes& data, size_t plain_size);

// Random RFC 4122 version 4 UUID, lowercase with hyphens.
std::string uuid4();

}  // namespace od
