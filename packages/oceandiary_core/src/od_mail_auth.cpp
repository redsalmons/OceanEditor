#include "od_mail_curl.hpp"
#include "od_mail_tokens.hpp"
#ifdef OD_HAVE_CURL
namespace od::mail {
namespace {
class PasswordAuth final : public Authenticator {
 public:
  explicit PasswordAuth(std::string password) : password_(std::move(password)) {}
  void apply(CURL* h, Resource) const override { curl_easy_setopt(h, CURLOPT_PASSWORD, password_.c_str()); }
  const std::string& bearer(Resource) const override { throw Error("BAD_CONFIG", "password is not a bearer token"); }
 private:
  std::string password_;
};
class OAuth2Auth final : public Authenticator {
 public:
  OAuth2Auth(std::string read, std::string send) : read_(std::move(read)), send_(std::move(send)) {}
  const std::string& bearer(Resource r) const override { return r == Resource::mail_read ? read_ : send_; }
  void apply(CURL* h, Resource r) const override { curl_easy_setopt(h, CURLOPT_XOAUTH2_BEARER, bearer(r).c_str()); }
 private:
  std::string read_, send_;
};
}  // namespace
Auth make_authenticator(const Config& c, const std::string& secret) {
  if (c.auth == "password") return std::make_shared<PasswordAuth>(secret);
  // A structured grant is usable by either protocol, regardless of the chosen sender.
  // A Graph profile must never use a bare Exchange bearer for an HTTPS request.
  if (c.send != "graph" && (secret.empty() || secret.front() != '{'))
    return std::make_shared<OAuth2Auth>(secret, secret);
  auto pair = ResourceTokens::decode(secret);
  return std::make_shared<OAuth2Auth>(std::move(pair.read), std::move(pair.send));
}

}  // namespace od::mail
#endif
