#include "od_mail_curl.hpp"
#include "od_proxy.hpp"
#include <algorithm>
namespace od::mail {

std::string graph_error_class(long http, const std::string& message) {
  if (http == 401) return "AUTH_FAILED";
  if (http == 413) return "TOO_LARGE";
  if (http == 429 || http >= 500) return "TEMPORARY";  // throttling / outage: the queue backs off and retries
  if (quota_text(message)) return "QUOTA";
  if (http == 403) return "AUTH_FAILED";
  return "REJECTED";
}

#ifdef OD_HAVE_CURL
namespace {
struct Reader {
  const std::string* s;
  size_t off;
};

size_t on_read(char* buf, size_t size, size_t n, void* user) {
  auto* r = static_cast<Reader*>(user);
  size_t len = std::min(size * n, r->s->size() - r->off);
  std::copy_n(r->s->data() + r->off, len, buf);
  r->off += len;
  return len;
}

// Graph's MIME-mode sendMail parses and rewrites the message, dropping every X- header. The
// structured form keeps them: custom headers ride in internetMessageHeaders (names must start
// with "x-"), which Graph emits as real X- headers on the outgoing mail.
json graph_message(const std::string& raw) {
  size_t sep = raw.find("\r\n\r\n"), sep_len = 4;
  if (sep == std::string::npos) {
    sep = raw.find("\n\n");
    sep_len = 2;
  }
  if (sep == std::string::npos) throw Error("BAD_MAIL", "missing header/body separator");
  std::string to, subject;
  json x = json::array();
  size_t pos = 0;
  while (pos < sep) {
    const size_t nl = raw.find('\n', pos);
    const size_t end = nl == std::string::npos || nl > sep ? sep : nl;
    std::string line = raw.substr(pos, end - pos);
    pos = end + 1;
    if (!line.empty() && line.back() == '\r') line.pop_back();
    const size_t c = line.find(':');
    if (c == std::string::npos) continue;
    const std::string key = lower(trim(line.substr(0, c)));
    if (key == "to") to = trim(line.substr(c + 1));
    else if (key == "subject") subject = trim(line.substr(c + 1));
    else if (key.rfind("x-", 0) == 0) x.push_back({{"name", trim(line.substr(0, c))}, {"value", trim(line.substr(c + 1))}});
  }
  const size_t lt = to.find('<'), gt = lt == std::string::npos ? std::string::npos : to.find('>', lt);
  const std::string addr = lt != std::string::npos && gt != std::string::npos ? to.substr(lt + 1, gt - lt - 1) : to;
  if (addr.empty()) throw Error("BAD_MAIL", "no recipient in mail for Graph send");
  return {{"subject", subject},
          {"body", {{"contentType", "Text"}, {"content", raw.substr(sep + sep_len)}}},
          {"toRecipients", json::array({json{{"emailAddress", {{"address", addr}}}}})},
          {"internetMessageHeaders", x}};
}
class SmtpSender final : public Sender, private CurlSession {
 public:
  SmtpSender(const Config& c, Auth auth) : CurlSession(c, std::move(auth)) { check(c_.smtp); }
  SendResult send(const std::vector<std::string>& raws) override {
    SendResult res;
    Easy e;
    setup(e, c_.smtp, "smtp", Resource::mail_send, "");
    const std::string addr = "<" + c_.address + ">";
    curl_slist* rcpt = curl_slist_append(nullptr, addr.c_str());
    curl_easy_setopt(e.h, CURLOPT_MAIL_FROM, addr.c_str());
    curl_easy_setopt(e.h, CURLOPT_MAIL_RCPT, rcpt);
    curl_easy_setopt(e.h, CURLOPT_UPLOAD, 1L);
    curl_easy_setopt(e.h, CURLOPT_READFUNCTION, on_read);
    Reader reader{nullptr, 0};
    curl_easy_setopt(e.h, CURLOPT_READDATA, &reader);
    for (const std::string& raw : raws) {
      reader = {&raw, 0};
      e.last_reply.clear();
      curl_easy_setopt(e.h, CURLOPT_INFILESIZE_LARGE, (curl_off_t)raw.size());
      const CURLcode rc = curl_easy_perform(e.h);
      if (rc != CURLE_OK) {
        res.error = classify(rc, e.last_reply);
        res.message = describe(rc, e);
        break;
      }
      ++res.accepted;
    }
    curl_slist_free_all(rcpt);
    return res;
  }
  json test() override {
    Easy e;
    setup(e, c_.smtp, "smtp", Resource::mail_send, "");
    curl_easy_setopt(e.h, CURLOPT_CUSTOMREQUEST, "NOOP");
    std::string sink;
    curl_easy_setopt(e.h, CURLOPT_WRITEFUNCTION, on_write);
    curl_easy_setopt(e.h, CURLOPT_WRITEDATA, &sink);
    const CURLcode rc = curl_easy_perform(e.h);
    if (rc != CURLE_OK) throw Error(classify(rc, e.last_reply), describe(rc, e));
    return {{"ok", true}, {"via", "smtp"}};
  }
};
class GraphSender final : public Sender, private CurlSession {
 public:
  GraphSender(const Config& c, Auth auth) : CurlSession(c, std::move(auth)) {}
  json test() override { return {{"ok", true}, {"via", "graph"}}; }
  // Structured Graph sendMail keeps custom headers via internetMessageHeaders; 202 means accepted.
  // Delivery is confirmed as for SMTP, by finding the X-MSG-ID back in the INBOX over IMAP.
  SendResult send(const std::vector<std::string>& raws) override {
    SendResult res;
    Easy e;
    const std::string auth = "Authorization: Bearer " + auth_->bearer(Resource::mail_send);
    curl_slist* hdr = curl_slist_append(nullptr, auth.c_str());
    hdr = curl_slist_append(hdr, "Content-Type: application/json");
    for (const std::string& raw : raws) {
      curl_easy_reset(e.h);
      curl_easy_setopt(e.h, CURLOPT_URL, "https://graph.microsoft.com/v1.0/me/sendMail");
      if (const std::string px = system_proxy_for("https://graph.microsoft.com/v1.0/me/sendMail"); !px.empty())
        curl_easy_setopt(e.h, CURLOPT_PROXY, px.c_str());
      curl_easy_setopt(e.h, CURLOPT_HTTPHEADER, hdr);
      const std::string body = json{{"message", graph_message(raw)}}.dump();
      curl_easy_setopt(e.h, CURLOPT_POSTFIELDS, body.c_str());
      curl_easy_setopt(e.h, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)body.size());
      std::string reply;
      curl_easy_setopt(e.h, CURLOPT_WRITEFUNCTION, on_write);
      curl_easy_setopt(e.h, CURLOPT_WRITEDATA, &reply);
      tls(e);
      const CURLcode rc = curl_easy_perform(e.h);
      if (rc != CURLE_OK) {
        res.error = classify(rc, "");
        res.message = describe(rc, e);
        break;
      }
      long http = 0;
      curl_easy_getinfo(e.h, CURLINFO_RESPONSE_CODE, &http);
      if (http == 202) {
        ++res.accepted;
        continue;
      }
      const json r = json::parse(reply, nullptr, false);
      const json err = r.is_object() ? r.value("error", json::object()) : json::object();
      const std::string msg = err.value("code", std::string()) + ": " + err.value("message", std::string());
      res.error = graph_error_class(http, msg);
      res.message = "Graph sendMail HTTP " + std::to_string(http) + " " + msg;
      break;
    }
    curl_slist_free_all(hdr);
    return res;
  }
};
// APPEND stores the MIME verbatim into the sync folder over IMAP — no submission, so nothing passes the
// provider's transport pipeline (no rewriting, no spam screening, no delivery delay). The read credential is
// reused; IMAP write needs no extra grant. Delivery is confirmed by the same X-MSG-ID header scan.
class ImapAppender final : public Sender, private CurlSession {
 public:
  ImapAppender(const Config& c, Auth auth) : CurlSession(c, std::move(auth)) { check(c_.imap); }
  SendResult send(const std::vector<std::string>& raws) override {
    SendResult res;
    Easy e;
    ensure_folder(e);  // self-healing: recreate a manually deleted sync folder
    setup(e, c_.imap, "imap", Resource::mail_read, mailbox_path(e.h, c_.folder));
    curl_easy_setopt(e.h, CURLOPT_UPLOAD, 1L);
    curl_easy_setopt(e.h, CURLOPT_READFUNCTION, on_read);
    Reader reader{nullptr, 0};
    curl_easy_setopt(e.h, CURLOPT_READDATA, &reader);
    for (const std::string& raw : raws) {
      reader = {&raw, 0};
      e.last_reply.clear();
      curl_easy_setopt(e.h, CURLOPT_INFILESIZE_LARGE, (curl_off_t)raw.size());
      const CURLcode rc = curl_easy_perform(e.h);
      if (rc != CURLE_OK) {
        res.error = classify(rc, e.last_reply);
        res.message = describe(rc, e);
        break;
      }
      ++res.accepted;
    }
    return res;
  }
  // Saving the account creates the folder here; nothing is appended.
  json test() override {
    Easy e;
    ensure_folder(e);
    return {{"ok", true}, {"via", "imap-append"}};
  }
};
}  // namespace
std::unique_ptr<Sender> make_sender(const Config& c, Auth auth) {
  if (c.send == "graph") return std::make_unique<GraphSender>(c, std::move(auth));
  if (c.send == "imap-append") return std::make_unique<ImapAppender>(c, std::move(auth));
  return std::make_unique<SmtpSender>(c, std::move(auth));
}

#endif
}  // namespace od::mail
