#include "od_mail_curl.hpp"
#include "od_proxy.hpp"
#include <algorithm>
#include <mutex>
#include <regex>

namespace od::mail {
std::string lower(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return (char)std::tolower(c); });
  return s;
}

std::string trim(std::string s) {
  const size_t a = s.find_first_not_of(" \t\r\n"), b = s.find_last_not_of(" \t\r\n");
  return a == std::string::npos ? "" : s.substr(a, b - a + 1);
}

bool quota_text(const std::string& reply) {
  static const std::regex quota_re("quota|limit|exceed|too many|rate|frequen|配额|上限|频率|超出|过多");
  return std::regex_search(lower(reply), quota_re);
}
#ifdef OD_HAVE_CURL
namespace {
std::once_flag g_curl_once;

bool loopback(const std::string& host) { return host == "localhost" || host == "127.0.0.1" || host == "::1"; }
int on_debug(CURL*, curl_infotype type, char* data, size_t n, void* user) {
  if (type != CURLINFO_HEADER_IN) return 0;
  std::string line(data, std::min<size_t>(n, 400));
  while (!line.empty() && (line.back() == '\r' || line.back() == '\n')) line.pop_back();
  if (line.empty()) return 0;
  Easy* e = static_cast<Easy*>(user);
  e->last_reply = line;
  e->last_replies.push_back(line);
  while (e->last_replies.size() > 4) e->last_replies.pop_front();
  return 0;
}
}  // namespace
Easy::Easy() {
  std::call_once(g_curl_once, [] { curl_global_init(CURL_GLOBAL_DEFAULT); });
  h = curl_easy_init();
  if (!h) throw Error("TEMPORARY", "curl_easy_init failed");
}
Easy::~Easy() { curl_easy_cleanup(h); }
size_t on_write(char* data, size_t size, size_t n, void* user) {
  static_cast<std::string*>(user)->append(data, size * n);
  return size * n;
}
int reply_code(const std::string& reply) {
  if (reply.size() >= 3 && std::isdigit((unsigned char)reply[0]) && std::isdigit((unsigned char)reply[1]) &&
      std::isdigit((unsigned char)reply[2]))
    return std::stoi(reply.substr(0, 3));
  return 0;
}

// Maps libcurl results and SMTP reply codes to the queue's error classes.
std::string classify(CURLcode rc, const std::string& reply) {
  const int code = reply_code(reply);
  const bool quota = quota_text(reply);
  if (rc == CURLE_LOGIN_DENIED || code == 535 || code == 534 || code == 530) return "AUTH_FAILED";
  if (rc == CURLE_PEER_FAILED_VERIFICATION || rc == CURLE_SSL_CONNECT_ERROR || rc == CURLE_USE_SSL_FAILED ||
      rc == CURLE_SSL_CACERT_BADFILE || rc == CURLE_SSL_CERTPROBLEM)
    return "TLS_FAILED";
  if (code == 552) return quota ? "QUOTA" : "TOO_LARGE";
  if (code >= 500 && code < 600) return quota ? "QUOTA" : "REJECTED";
  if (code >= 400 && code < 500 && quota) return "QUOTA";
  return "TEMPORARY";
}

std::string describe(CURLcode rc, const Easy& e) {
  // SMTP replies carry a numeric code (>=400 means failure); IMAP/POP3 answers are tagged
  // NO/BAD text — reply_code 0 — where the trailing lines show what the server did before
  // dropping us (rate limits often answer then reset).
  const int code = reply_code(e.last_reply);
  std::string text = !e.last_reply.empty() && (code >= 400 || code == 0)
                         ? [&] {
                             std::string t;
                             for (const std::string& r : e.last_replies) t += (t.empty() ? "" : " | ") + r;
                             return t;
                           }()
                         : e.err[0] ? std::string(e.err) : curl_easy_strerror(rc);
  return text + " [" + e.target + " proxy=" + (e.proxy.empty() ? "none" : e.proxy) + " curl=" + std::to_string((int)rc) + "]";
}

void CurlSession::check(const Endpoint& p) const {
  if (p.host.empty() || p.port <= 0) throw Error("BAD_CONFIG", "mail server host and port are required");
  if (p.security == "plain" && !(c_.allow_insecure && loopback(p.host)))
    throw Error("BAD_CONFIG", "unencrypted connections are only allowed to a local test server");
}
// Certificate checks, CA store, timeouts and error buffer shared by the mail protocols and Graph.
void CurlSession::tls(Easy& e) const {
  curl_easy_setopt(e.h, CURLOPT_SSL_VERIFYPEER, 1L);
  curl_easy_setopt(e.h, CURLOPT_SSL_VERIFYHOST, 2L);
#ifdef _WIN32
  // The OpenSSL backend ships no default CA bundle on Windows; use the OS certificate store (curl >= 8.5).
  curl_easy_setopt(e.h, CURLOPT_SSL_OPTIONS, CURLSSLOPT_NATIVE_CA);
#else
  // iOS/Android give OpenSSL no usable CA store (no filesystem bundle), so the app ships a PEM.
  // On macOS the system backend (SecureTransport) ignores CAINFO and keeps using the keychain.
  if (!c_.ca_bundle.empty()) curl_easy_setopt(e.h, CURLOPT_CAINFO, c_.ca_bundle.c_str());
#endif
  curl_easy_setopt(e.h, CURLOPT_TIMEOUT, c_.timeout);
  curl_easy_setopt(e.h, CURLOPT_CONNECTTIMEOUT, 20L);
  curl_easy_setopt(e.h, CURLOPT_NOSIGNAL, 1L);
  curl_easy_setopt(e.h, CURLOPT_ERRORBUFFER, e.err);
  e.err[0] = 0;
}

std::string mailbox_path(CURL* h, const std::string& mailbox) {
  if (mailbox.empty()) return "/";
  char* esc = curl_easy_escape(h, mailbox.c_str(), (int)mailbox.size());
  std::string p = "/" + std::string(esc);
  curl_free(esc);
  return p;
}

void CurlSession::setup(Easy& e, const Endpoint& p, const char* scheme, Resource r, const std::string& path) const {
  curl_easy_reset(e.h);
  const std::string url = std::string(scheme) + (p.security == "ssl" ? "s" : "") + "://" + p.host + ":" +
                        std::to_string(p.port) + path;
  curl_easy_setopt(e.h, CURLOPT_URL, url.c_str());
  e.target = url;
  e.proxy = system_proxy_for(url);
  if (!e.proxy.empty()) curl_easy_setopt(e.h, CURLOPT_PROXY, e.proxy.c_str());
  curl_easy_setopt(e.h, CURLOPT_USERNAME, c_.username.c_str());
  auth_->apply(e.h, r);
  curl_easy_setopt(e.h, CURLOPT_USE_SSL, p.security == "starttls" ? (long)CURLUSESSL_ALL : (long)CURLUSESSL_NONE);
  tls(e);
  curl_easy_setopt(e.h, CURLOPT_VERBOSE, 1L);  // feeds on_debug; only server replies are kept
  curl_easy_setopt(e.h, CURLOPT_DEBUGFUNCTION, on_debug);
  curl_easy_setopt(e.h, CURLOPT_DEBUGDATA, &e);
}

// A tagged IMAP reply is "<tag> <OK|NO|BAD> text"; scan each transcript line.
static bool tagged_no(const std::string& reply) {
  size_t pos = 0;
  while (pos < reply.size()) {
    const size_t end = reply.find('\n', pos);
    const size_t sp = reply.find(' ', pos);
    if (sp != std::string::npos && (end == std::string::npos || sp < end)) {
      const std::string res = lower(reply.substr(sp + 1, 3));
      if (res == "no " || res == "bad") return true;
    }
    if (end == std::string::npos) break;
    pos = end + 1;
  }
  return false;
}

// STATUS re-check on the same handle — reconnects if CREATE's NO already killed
// the session (sina BYEs it) — to tell "already exists" from a real failure.
static bool status_folder(Easy& e, const std::string& folder) {
  const std::string cmd = "STATUS \"" + folder + "\" (UIDVALIDITY)";
  curl_easy_setopt(e.h, CURLOPT_CUSTOMREQUEST, cmd.c_str());
  std::string sink, reply;
  curl_easy_setopt(e.h, CURLOPT_WRITEDATA, &sink);
  curl_easy_setopt(e.h, CURLOPT_HEADERDATA, &reply);
  return curl_easy_perform(e.h) == CURLE_OK && !tagged_no(reply);
}

// CREATE can fail NO even when the folder exists — sina answers "name invalid"
// (and may BYE the session) — so STATUS once on failure: continue when the folder
// is really there, otherwise surface the CREATE error.
void CurlSession::ensure_folder(Easy& e) const {
  if (lower(c_.folder) == "inbox") return;
  setup(e, c_.imap, "imap", Resource::mail_read, "/");
  const std::string cmd = "CREATE \"" + c_.folder + "\"";
  curl_easy_setopt(e.h, CURLOPT_CUSTOMREQUEST, cmd.c_str());
  std::string sink, reply;
  curl_easy_setopt(e.h, CURLOPT_WRITEFUNCTION, on_write);
  curl_easy_setopt(e.h, CURLOPT_WRITEDATA, &sink);
  curl_easy_setopt(e.h, CURLOPT_HEADERFUNCTION, on_write);
  curl_easy_setopt(e.h, CURLOPT_HEADERDATA, &reply);
  const CURLcode rc = curl_easy_perform(e.h);
  if (rc == CURLE_OK && !tagged_no(reply)) return;
  const Error err(classify(rc, e.last_reply), describe(rc, e));
  if (status_folder(e, c_.folder)) return;
  throw err;
}
#endif

}  // namespace od::mail
