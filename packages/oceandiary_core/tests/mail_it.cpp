// SMTP/IMAP integration test against a real local server (GreenMail). Run through tools/mail_it.sh, which starts the
// server and sets OD_IT_SMTP_PORT / OD_IT_IMAP_PORT. Without them the test is skipped.
#include <curl/curl.h>

#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <functional>
#include <thread>

#include "od_engine.hpp"
#include "od_mail.hpp"

using namespace od;
namespace fs = std::filesystem;

static int g_failed = 0;
#define CHECK(cond)                                                       \
  do {                                                                    \
    if (!(cond)) {                                                        \
      ++g_failed;                                                         \
      std::printf("    FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);     \
    }                                                                     \
  } while (0)

static int env_port(const char* name) {
  const char* v = std::getenv(name);
  return v ? std::atoi(v) : 0;
}

static json account(const std::string& user) {
  return {{"smtp", {{"host", "127.0.0.1"}, {"port", env_port("OD_IT_SMTP_PORT")}, {"security", "plain"}}},
          {"imap", {{"host", "127.0.0.1"}, {"port", env_port("OD_IT_IMAP_PORT")}, {"security", "plain"}}},
          {"username", user},
          {"address", user},
          {"allow_insecure", true},
          {"timeout", 30}};
}

// imap-append profile: no smtp block, mail is stored into the dedicated sync folder instead.
static json append_account(const std::string& user) {
  json a = account(user);
  a.erase("smtp");
  a["send"] = "imap-append";
  a["folder"] = "TideNode";
  return a;
}

static size_t sink(char* d, size_t s, size_t n, void* u) {
  static_cast<std::string*>(u)->append(d, s * n);
  return s * n;
}

struct Upload {
  const std::string* s;
  size_t off;
};
static size_t source(char* buf, size_t s, size_t n, void* u) {
  auto* up = static_cast<Upload*>(u);
  size_t len = std::min(s * n, up->s->size() - up->off);
  std::copy_n(up->s->data() + up->off, len, buf);
  up->off += len;
  return len;
}

// Raw IMAP helper for test setup and assertions. `upload` appends a message to `mailbox`.
static std::string imap(const std::string& user, const std::string& mailbox, const std::string& cmd, const std::string* upload = nullptr) {
  CURL* h = curl_easy_init();
  std::string url = "imap://127.0.0.1:" + std::to_string(env_port("OD_IT_IMAP_PORT")) + "/" + mailbox, out;
  curl_easy_setopt(h, CURLOPT_URL, url.c_str());
  curl_easy_setopt(h, CURLOPT_USERNAME, user.c_str());
  curl_easy_setopt(h, CURLOPT_PASSWORD, "secret");
  curl_easy_setopt(h, CURLOPT_WRITEFUNCTION, sink);
  curl_easy_setopt(h, CURLOPT_WRITEDATA, &out);
  Upload up{upload, 0};
  if (upload) {
    curl_easy_setopt(h, CURLOPT_UPLOAD, 1L);
    curl_easy_setopt(h, CURLOPT_READFUNCTION, source);
    curl_easy_setopt(h, CURLOPT_READDATA, &up);
    curl_easy_setopt(h, CURLOPT_INFILESIZE_LARGE, (curl_off_t)upload->size());
  } else {
    curl_easy_setopt(h, CURLOPT_CUSTOMREQUEST, cmd.c_str());
  }
  CURLcode rc = curl_easy_perform(h);
  curl_easy_cleanup(h);
  if (rc != CURLE_OK) throw Error("IT_IMAP", curl_easy_strerror(rc) + std::string(" for ") + cmd);
  return out;
}

static size_t count_search(const std::string& reply) {
  size_t pos = reply.find("* SEARCH"), n = 0;
  if (pos == std::string::npos) return 0;
  std::string rest = reply.substr(pos + 8, reply.find('\n', pos) - pos - 8);
  for (size_t i = 0; i < rest.size(); ++i)
    if (std::isdigit((unsigned char)rest[i]) && (i == 0 || rest[i - 1] == ' ')) ++n;
  return n;
}

struct Device {
  std::unique_ptr<Engine> e;
  Device(const fs::path& dir, const std::string& name, const std::string& user) {
    EngineOptions o;
    o.mail_address = user;
    o.mailbox_address = user;
    e = std::make_unique<Engine>((dir / (name + ".db")).string(), Identity::generate("acct_it", name), o);
    e->set_transport(mail::make_transport(account(user), "secret"));
  }
};

int main() {
  try {
  if (!env_port("OD_IT_SMTP_PORT") || !env_port("OD_IT_IMAP_PORT")) {
    std::printf("mail_it skipped: OD_IT_SMTP_PORT / OD_IT_IMAP_PORT not set\n");
    return 0;
  }
  const std::string user = "sync@oceandiary.test";
  fs::path dir = fs::temp_directory_path() / ("od_it_" + random_hex(4));
  fs::create_directories(dir);

  // 1. login check without sending
  json t = mail::test_account(account(user), "secret");
  CHECK(t["send"].value("ok", false));
  CHECK(t["receive"].value("ok", false));
  json bad = mail::test_account(account(user), "wrong");
  CHECK(bad["receive"]["error"]["code"] == "AUTH_FAILED");

  // 2-5. Devices hold their databases open; scope them so fs::remove_all works on Windows.
  {
  // 2. both creating and editing a diary deliver exactly one sealed mail.
  Device a(dir, "a", user), b(dir, "b", user);
  auto round = [&] {
    a.e->sync();
    b.e->sync();
  };
  round();
  round();
  a.e->device_approve("pair:" + b.e->status()["pairing_fp"].get<std::string>());
  b.e->device_approve("pair:" + a.e->status()["pairing_fp"].get<std::string>());
  round();
  round();
  std::string body;
  for (int i = 0; i < 400; ++i) body += "第 " + std::to_string(i) + " 行 " + random_hex(8) + "\n";
  round();
  round();
  auto sealed_count = [&] { return count_search(imap(user, "INBOX", "UID SEARCH HEADER X-DAIRY-MSG sealed")); };
  const auto before = sealed_count();
  const std::string id = a.e->note_create({{"title", "via smtp"}, {"body", body}})["dairy_id"];
  round();
  round();
  json nb = b.e->note_get(id);
  CHECK(nb["body"] == body);
  CHECK(nb["title"] == "via smtp");
  CHECK(sealed_count() == before + 1);
  a.e->note_update(id, {{"body", body + "edited"}});
  round();
  CHECK(b.e->note_get(id)["body"] == body + "edited");
  CHECK(sealed_count() == before + 2);
  json sa = a.e->status();
  CHECK(sa["outbox_unsent"] == 0);
  CHECK(sa["outbox_verified"].get<int>() > 0);
  CHECK(sa["send_error"].is_null());
  // processed sync mails were marked read, nothing was moved or deleted
  CHECK(count_search(imap(user, "INBOX", "UID SEARCH UNSEEN HEADER X-DAIRY-MSG sealed")) == 0);
  CHECK(count_search(imap(user, "INBOX", "UID SEARCH HEADER X-DAIRY-VERSION 1")) == 0);
  const size_t in_inbox = count_search(imap(user, "INBOX", "UID SEARCH HEADER X-DAIRY-MSG sealed"));

  // 3. a mail that fails processing stays unread
  std::string junk_raw = "From: " + user + "\r\nTo: " + user + "\r\nSubject: Sync\r\nMessage-ID: <broken-1@oceandiary>\r\n"
                         "X-DAIRY-MSG: sealed\r\nContent-Type: application/octet-stream\r\nContent-Transfer-Encoding: base64\r\n\r\nbm90IGpzb24=\r\n";
  auto smtp = mail::make_transport(account(user), "secret");
  CHECK(smtp->send_batch({junk_raw}).accepted == 1);
  b.e->sync();
  CHECK(count_search(imap(user, "INBOX", "UID SEARCH UNSEEN HEADER X-DAIRY-MSG sealed")) == 1);

  // 4. sync mails in the junk folder are counted, not fetched, and left untouched
  imap(user, "", "CREATE Junk");
  std::string spam = junk_raw;
  spam.replace(spam.find("broken-1"), 8, "spammed1");
  imap(user, "Junk", "", &spam);
  imap(user, "Junk", "UID STORE 1:* -FLAGS (\\Seen)");  // libcurl's APPEND always sets \Seen; start unread
  CHECK(count_search(imap(user, "Junk", "UID SEARCH UNSEEN HEADER X-DAIRY-MSG sealed")) == 1);
  b.e->set_transport(mail::make_transport(account(user), "secret")); // fresh folder-scan interval
  b.e->sync();
  CHECK(b.e->status()["junk"]["count"] == 1);
  CHECK(count_search(imap(user, "Junk", "UID SEARCH UNSEEN HEADER X-DAIRY-MSG sealed")) == 1);
  CHECK(count_search(imap(user, "INBOX", "UID SEARCH HEADER X-DAIRY-MSG sealed")) == in_inbox + 1);

  // 5. wrong credentials: queue keeps the mail, reports AUTH_FAILED and pauses
  Device c(dir, "c", user);
  c.e->set_transport(mail::make_transport(account(user), "wrong"));
  c.e->note_create({{"title", "t"}, {"body", "b"}});
  c.e->sync();
  json sc = c.e->status();
  CHECK(sc["send_error"]["code"] == "AUTH_FAILED");
  CHECK(sc["send_paused"] == "AUTH_FAILED");
  CHECK(sc["outbox_unsent"].get<int>() > 0);
  c.e->set_transport(mail::make_transport(account(user), "secret"));
  c.e->retry_now();
  c.e->sync();
  CHECK(c.e->status()["outbox_unsent"] == 0);

  // 6. imap-append: account save creates the sync folder; mail lands there directly, self-confirms
  // on the next pull, and INBOX stays untouched.
  json td = mail::test_account(append_account(user), "secret");
  CHECK(td["send"].value("ok", false));
  CHECK(td["send"].value("via", std::string()) == "imap-append");
  CHECK(td["receive"].value("ok", false));
  CHECK(imap(user, "", "LIST \"\" \"TideNode\"").find("TideNode") != std::string::npos);
  const size_t inbox_hellos = count_search(imap(user, "INBOX", "UID SEARCH HEADER X-DAIRY-MSG hello"));
  Device d(dir, "d", user);
  d.e->set_transport(mail::make_transport(append_account(user), "secret"));
  d.e->sync();  // hello is appended, not sent
  CHECK(count_search(imap(user, "TideNode", "UID SEARCH HEADER X-DAIRY-MSG hello")) >= 1);
  d.e->sync();
  json sd = d.e->status();
  CHECK(sd["outbox_verified"].get<int>() > 0);
  CHECK(count_search(imap(user, "INBOX", "UID SEARCH HEADER X-DAIRY-MSG hello")) == inbox_hellos);
  }

  fs::remove_all(dir);
  std::printf("mail_it %s\n", g_failed ? "FAILED" : "passed");
  return g_failed ? 1 : 0;
  } catch (const std::exception& e) {
    std::printf("mail_it EXC: %s\n", e.what());
    return 2;
  }
}
