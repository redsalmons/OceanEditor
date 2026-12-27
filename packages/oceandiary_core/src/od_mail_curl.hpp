#pragma once
#include "od_mail_parts.hpp"

namespace od::mail {
bool quota_text(const std::string& reply);
}  // namespace od::mail

#ifdef OD_HAVE_CURL
#include <curl/curl.h>

#include <deque>

namespace od::mail {
struct Easy {
  CURL* h;
  std::string last_reply;
  std::deque<std::string> last_replies;  // trailing server lines for describe()
  char err[CURL_ERROR_SIZE] = {};
  std::string target;  // last URL and system proxy handed to libcurl, reported by describe()
  std::string proxy;
  Easy();
  ~Easy();
  Easy(const Easy&) = delete;
  Easy& operator=(const Easy&) = delete;
};
struct Authenticator {
  virtual ~Authenticator() = default;
  virtual void apply(CURL* h, Resource r) const = 0;
  virtual const std::string& bearer(Resource r) const = 0;
};
using Auth = std::shared_ptr<const Authenticator>;
Auth make_authenticator(const Config&, const std::string& secret);

// Immutable session settings; each protocol owns its own curl handle(s).
class CurlSession {
 public:
  CurlSession(const Config& c, Auth auth) : c_(c), auth_(std::move(auth)) {}
 protected:
  Config c_;
  Auth auth_;
  void check(const Endpoint& endpoint) const;
  void tls(Easy& e) const;
  // URL scheme is explicit: APPEND uses "imap" with mail_read credentials; SMTP uses "smtp" with mail_send.
  void setup(Easy& e, const Endpoint& endpoint, const char* scheme, Resource r, const std::string& path) const;
  // CREATE the sync folder; INBOX always exists and an "already exists" reply is success. Callers run this on
  // account save (test()) and before each pull/send so a manually deleted folder is recreated.
  void ensure_folder(Easy& e) const;
};
std::string mailbox_path(CURL*, const std::string& mailbox);
size_t on_write(char*, size_t, size_t, void*);
std::string classify(CURLcode, const std::string& reply);
std::string describe(CURLcode, const Easy&);
std::string lower(std::string);
std::string trim(std::string);
std::unique_ptr<Sender> make_sender(const Config&, Auth);
std::unique_ptr<Receiver> make_receiver(const Config&, Auth);
}  // namespace od::mail
#endif
