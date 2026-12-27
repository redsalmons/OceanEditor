#pragma once
#include <memory>

#include "od_engine.hpp"

namespace od::mail {

// Mail account settings. `security` is "ssl" (implicit TLS), "starttls" (mandatory upgrade) or "plain"; plain is only
// accepted with allow_insecure on a loopback host (local test servers).
struct Endpoint {
  std::string host;
  int port = 0;
  std::string security = "ssl";
};

struct Config {
  std::string receive = "imap";
  Endpoint smtp, imap;  // smtp is unused (and may be absent) when send is "graph" or "imap-append"
  std::string send = "smtp";  // "smtp", "graph" (Microsoft Graph sendMail; needs auth xoauth2) or "imap-append"
  // Sync mailbox shared by both directions: the receiver reads it and "imap-append" writes into it.
  // A dedicated folder keeps protocol mail out of the user's INBOX.
  std::string folder = "INBOX";
  std::string username;
  std::string address;  // sync address: From and To of every protocol mail
  std::string auth = "password";  // "password" (PLAIN/LOGIN) or "xoauth2" (secret is an OAuth2 access token)
  std::string ca_bundle;  // PEM file for CURLOPT_CAINFO; empty falls back to the backend's default store
  bool allow_insecure = false;
  long timeout = 60;
  static Config parse(const json& j);
};

// Sends with SMTP or Microsoft Graph and reads the INBOX with IMAP (libcurl). Mails are never moved or deleted; the
// junk folder is only searched. The secret (password / app password / OAuth2 credential) lives in memory only; with
// send == "graph" it is the {"mail_read","mail_send"} JSON credential from od_oauth.
std::shared_ptr<Transport> make_transport(const json& config, const std::string& secret);

// Checks both sides without sending anything: {"send": {...}, "receive": {...}} with "ok" or "error" per side. The SMTP
// side logs in; the Graph side reports the Mail.Send grant the token endpoint already confirmed.
json test_account(const json& config, const std::string& secret);

// Queue error class for a failed Graph sendMail reply (HTTP status + Graph "code: message").
std::string graph_error_class(long http, const std::string& message);

bool available();

}  // namespace od::mail
