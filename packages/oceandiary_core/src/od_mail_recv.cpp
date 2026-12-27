#include "od_mail_curl.hpp"
#ifdef OD_HAVE_CURL
#include <algorithm>
#include <chrono>
#include <mutex>
#include <regex>
#include <set>
#include <sstream>
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
namespace od::mail {
namespace {
#if defined(__ANDROID__) || (defined(__APPLE__) && TARGET_OS_IPHONE)
constexpr bool kSingleLiteralFetch = true;
#else
constexpr bool kSingleLiteralFetch = false;
#endif
class ImapReceiver final : public Receiver, private CurlSession {
 public:
  ImapReceiver(const Config& c, Auth auth) : CurlSession(c, std::move(auth)) { check(c_.imap); }
  // A non-default sync folder is part of the identity: switching folders resets the cursor via set_transport.
  std::string id() const override {
    std::string id = "imap:" + c_.username + "@" + c_.imap.host + ":" + std::to_string(c_.imap.port);
    if (lower(c_.folder) != "inbox") id += "/" + c_.folder;
    return id;
  }
  FetchResult fetch_new(std::string& cursor, const std::set<std::string>& self_ids) override {
    FetchResult out;
    // One transport, one IMAP session: every command in the pull shares e_'s
    // connection, so the provider sees a single login instead of one per mail.
    std::lock_guard<std::recursive_mutex> lk(imap_mu_);
    ensure_folder(e_);  // recreate a manually deleted sync folder before STATUS fails on it
    // Cursor "uidvalidity:last_uid"; a new UIDVALIDITY restarts from the beginning (receivers deduplicate).
    const std::string status = imap("", "STATUS \"" + c_.folder + "\" (UIDVALIDITY)");
    std::smatch m;
    if (!std::regex_search(status, m, std::regex(R"(UIDVALIDITY\s+(\d+))"))) throw Error("TEMPORARY", "no UIDVALIDITY in STATUS reply");
    // Mobile cursors saved before literal-aware reads may have skipped valid diary mail.
    const std::string validity = (kSingleLiteralFetch ? "peek2-" : "") + m[1].str();
    int64_t last = 0;
    size_t colon = cursor.find(':');
    if (colon != std::string::npos && cursor.substr(0, colon) == validity) last = std::stoll(cursor.substr(colon + 1));

    // Enumerate new UIDs directly — providers like 163 do not index SEARCH content
    // criteria and their STATUS reply omits UIDNEXT, and private mail bodies must not be
    // touched. One unconditional headers-only UID FETCH returns what we need. 163 clamps
    // "N:*" to the largest UID when N exceeds it (returning that message instead of an
    // empty result), so everything must be filtered to uid > last on the client side.
    const PeekResult pk = peek(c_.folder, last, &out.peek_sample);
    const std::set<int64_t> unseen_set(pk.unseen.begin(), pk.unseen.end());
    int64_t max_uid = last;
    for (int64_t u : pk.all) {
      if (u <= last) continue;  // clamped repeat of an already-seen message
      max_uid = std::max(max_uid, u);
      ++out.inbox_all;
    }
    std::vector<int64_t> cand;
    for (int64_t u : pk.proto) {
      if (u <= last) continue;
      auto it = pk.msgid.find(u);
      if (it != pk.msgid.end() && self_ids.count(it->second)) {
        out.self.push_back({std::to_string(u), it->second});  // confirmed delivered by headers alone
        continue;
      }
      cand.push_back(u);
    }
    const bool truncated = cand.size() > kFetchLimit;
    if (truncated) cand.resize(kFetchLimit);
    out.inbox_proto = (int64_t)cand.size();
    {
      std::lock_guard<std::mutex> lk(mu_);
      unseen_.clear();
      for (int64_t u : cand)
        if (unseen_set.count(u)) unseen_.insert(std::to_string(u));  // restore unread on failure
    }
    int64_t fetched_max = 0;
    for (int64_t uid : cand) {
      // libcurl's native UID fetch (BODY[]) marks the mail \Seen; mark_failed() restores mails that were unread.
      std::string raw;
      setup(e_, c_.imap, "imap", Resource::mail_read, mailbox_path(e_.h, c_.folder) + "/;UID=" + std::to_string(uid));
      curl_easy_setopt(e_.h, CURLOPT_WRITEFUNCTION, on_write);
      curl_easy_setopt(e_.h, CURLOPT_WRITEDATA, &raw);
      CURLcode rc = curl_easy_perform(e_.h);
      if (rc != CURLE_OK) throw Error(classify(rc, e_.last_reply), describe(rc, e_));
      out.mails.push_back({std::to_string(uid), raw});
      fetched_max = uid;
    }
    // Advance past everything enumerated only when the candidate list was not truncated;
    // otherwise stop at the last fetched uid so remaining protocol mails arrive next pull.
    last = truncated ? std::max(last, fetched_max) : std::max(last, max_uid);
    cursor = validity + ":" + std::to_string(last);

    // Other folders: periodic headers-only scan. Providers like 163 auto-file bulk-looking mail into
    // 订阅邮件/广告邮件 (or 垃圾邮件) while webmail still shows it as "收件箱" — protocol mail found
    // there is reported for the user alert but never processed.
    const auto now = std::chrono::steady_clock::now();
    if (now - folder_scan_at_ >= std::chrono::minutes(5)) {
      folder_scan_at_ = now;
      // Providers may also MIRROR appended mail into other folders (sina files self-sent mail into
      // 其它邮件): a copy whose X-MSG-ID exists in the sync folder is a duplicate, not a misfiling.
      std::set<std::string> home_ids;
      try {
        for (const auto& [uid, mid] : peek(c_.folder, 0, nullptr).msgid) home_ids.insert(mid);
      } catch (const std::exception&) {
      }  // unreachable sync folder — unknowns still count as misfiled
      for (const auto& [flags, folder] : list_folders()) {
        // IMAP INBOX is case-insensitive; servers may list "Inbox". The sync folder is protocol mail's
        // proper home, not a finding.
        const std::string lfold = lower(folder);
        if (lfold == "inbox" || lfold == lower(c_.folder)) continue;
        const std::string lf = lower(flags);
        if (lf.find("\\noselect") != std::string::npos) continue;
        // The scan exists only to alert on protocol mail found outside INBOX. Our own outgoing
        // copies legitimately sit in \Sent, and user-deleted mail belongs in \Trash — neither is a
        // finding. Aggregate views (\All, \Flagged, Gmail's \Important) repeat mail filed elsewhere.
        // Any other folder holding protocol mail means the provider misfiled it.
        if (lf.find("\\sent") != std::string::npos || lf.find("\\trash") != std::string::npos ||
            lf.find("\\all") != std::string::npos || lf.find("\\flagged") != std::string::npos ||
            lf.find("\\important") != std::string::npos)
          continue;
        PeekResult fk;
        try {
          fk = peek(folder, 0, nullptr);
        } catch (const std::exception&) {
          out.folder_scan[folder] = -1;
          continue;
        }
        out.folder_scan[folder] = (int64_t)fk.proto.size();
        for (const int64_t uid : fk.proto) {
          const auto it = fk.msgid.find(uid);
          if (it != fk.msgid.end() && home_ids.count(it->second)) continue;  // mirror, not a finding
          ++out.junk_count;
        }
      }
    }
    return out;
  }

  // All selectable folders as (flags, name) pairs.
  std::vector<std::pair<std::string, std::string>> list_folders() {
    std::vector<std::pair<std::string, std::string>> out;
    std::istringstream in(imap("", "LIST \"\" \"*\""));
    static const std::regex list_re(R"re(^\* LIST \(([^)]*)\) (?:"[^"]*"|NIL) (?:"((?:[^"\\]|\\.)*)"|(\S+)))re");
    std::string line;
    std::smatch m;
    while (std::getline(in, line)) {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      if (!std::regex_search(line, m, list_re)) continue;
      std::string name = m[2].matched ? m[2].str() : m[3].str();
      std::string nm;
      for (size_t i = 0; i < name.size(); ++i) {
        if (name[i] == '\\' && i + 1 < name.size()) nm += name[++i];
        else nm += name[i];
      }
      out.push_back({m[1].str(), nm});
    }
    return out;
  }

  // One headers-only UID FETCH reply decoded per mail. Servers order FETCH attrs freely
  // (e.g. "(FLAGS () UID n BODY[...]"), so blocks split on "* seq FETCH" first.
  struct PeekResult {
    std::vector<int64_t> all;     // uids present in the reply
    std::vector<int64_t> proto;   // uids carrying a recognised outer route
    std::vector<int64_t> unseen;  // uids without \Seen
    std::map<int64_t, std::string> msgid;  // X-MSG-ID token for protocol candidates
  };
  static void read_route(PeekResult& r, int64_t uid, const std::string& headers) {
    static const std::regex route(R"((^|\n)x-dairy-msg:[ \t]*(hello|sealed|approve)[ \t]*\r?\n)", std::regex::icase);
    static const std::regex mid(R"((^|\n)x-msg-id:[ \t]*([^ \t\r\n]+))", std::regex::icase);
    if (!std::regex_search(headers, route)) return;
    r.proto.push_back(uid);
    std::smatch im;
    if (std::regex_search(headers, im, mid)) r.msgid[uid] = im[2].str();
  }

  PeekResult peek(const std::string& folder, int64_t last, std::string* sample) {
    const std::string fields = "BODY.PEEK[HEADER.FIELDS (X-DAIRY-MSG X-MSG-ID)]";
    const std::string range = "UID FETCH " + std::to_string(last + 1) + ":*";
    const auto resp = imap(folder, range + (kSingleLiteralFetch ? " (UID FLAGS)" : " (UID FLAGS " + fields + ")"));
    if (sample) *sample = resp.substr(0, 300);
    auto result = parse_peek(resp);
    if (!kSingleLiteralFetch) return result;
    // curl 8.17 ends a custom FETCH transfer at the first literal and delivers the
    // FETCH line plus its literal to WRITEFUNCTION. Request one literal per transfer.
    static const std::regex literal(R"(\{([0-9]+)\}\r\n)");
    for (const auto uid : result.all) {
      if (uid <= last) continue;
      auto body = imap(folder, "UID FETCH " + std::to_string(uid) + " (" + fields + ")", true);
      if (body.empty()) continue;  // expunged after enumeration
      std::smatch m;
      if (!std::regex_search(body, m, literal)) throw Error("TEMPORARY", "missing IMAP header literal");
      const size_t start = m.position() + m.length();
      const auto length = std::stoull(m[1].str());
      if (length > body.size() - start) throw Error("TEMPORARY", "incomplete IMAP header literal");
      read_route(result, uid, body.substr(start, length));
    }
    return result;
  }

  PeekResult parse_peek(const std::string& resp) {
    PeekResult r;
    static const std::regex blk(R"(\*\s*\d+\s+FETCH)", std::regex::icase);
    static const std::regex uid_re(R"(UID\s+(\d+))", std::regex::icase);
    static const std::regex flags_re(R"(FLAGS\s*\(([^)]*)\))", std::regex::icase);
    std::vector<size_t> starts;
    for (std::sregex_iterator it(resp.begin(), resp.end(), blk), end; it != end; ++it) starts.push_back((size_t)it->position());
    for (size_t i = 0; i < starts.size(); ++i) {
      const size_t b = starts[i];
      const size_t e2 = i + 1 < starts.size() ? starts[i + 1] : resp.size();
      std::string seg = resp.substr(b, e2 - b);
      for (char& c : seg) c = (char)std::tolower((unsigned char)c);
      std::smatch m;
      if (!std::regex_search(seg, m, uid_re)) continue;
      const int64_t uid = std::stoll(m[1].str());
      r.all.push_back(uid);
      read_route(r, uid, seg);
      std::smatch fm;
      if (!std::regex_search(seg, fm, flags_re) || fm[1].str().find("\\seen") == std::string::npos) r.unseen.push_back(uid);
    }
    return r;
  }

  // refs from outside the sync folder are encoded "folder:uid"; plain numbers are sync-folder UIDs.
  void mark_processed(const std::vector<std::string>& refs) override {
    std::map<std::string, std::vector<std::string>> by;
    for (const std::string& r : refs) {
      const size_t pos = r.rfind(':');
      if (pos == std::string::npos) by[c_.folder].push_back(r);
      else by[r.substr(0, pos)].push_back(r.substr(pos + 1));
    }
    for (const auto& [folder, uids] : by) store(uids, "+FLAGS.SILENT (\\Seen)", folder);
  }

  void mark_failed(const std::vector<std::string>& refs) override {
    std::vector<std::string> restore;
    {
      std::lock_guard<std::mutex> lk(mu_);
      for (const std::string& r : refs)
        if (r.find(':') == std::string::npos && unseen_.count(r)) restore.push_back(r);
    }
    store(restore, "-FLAGS.SILENT (\\Seen)", c_.folder);
  }
  json test() override {
    std::lock_guard<std::recursive_mutex> lk(imap_mu_);
    ensure_folder(e_);
    imap("", "STATUS \"" + c_.folder + "\" (UIDVALIDITY)");
    return {{"ok", true}, {"junk_folder", junk_folder()}};
  }
 private:
  static constexpr size_t kFetchLimit = 200;

  // 163/126 require an IMAP ID command (RFC 2971) right after login, otherwise the server reports Unsafe Login.
  bool needs_imap_id() const {
    const std::string h = lower(c_.imap.host);
    return h.find("163.com") != std::string::npos || h.find("126.com") != std::string::npos;
  }

  std::string imap(const std::string& mailbox, const std::string& command, bool literal_body = false) {
    std::lock_guard<std::recursive_mutex> lk(imap_mu_);
    const bool need_id = needs_imap_id();
    setup(e_, c_.imap, "imap", Resource::mail_read, need_id ? "" : mailbox_path(e_.h, mailbox));
    if (need_id) {
      curl_easy_setopt(e_.h, CURLOPT_CUSTOMREQUEST, "ID (\"name\" \"OceanDiary\" \"version\" \"1.6\")");
      std::string ignored;
      curl_easy_setopt(e_.h, CURLOPT_WRITEFUNCTION, on_write);
      curl_easy_setopt(e_.h, CURLOPT_WRITEDATA, &ignored);
      CURLcode idrc = curl_easy_perform(e_.h);
      if (idrc != CURLE_OK) throw Error(classify(idrc, e_.last_reply), describe(idrc, e_));
      // Same handle: the logged-in connection is reused for the real command.
      const std::string url = std::string("imap") + (c_.imap.security == "ssl" ? "s" : "") + "://" + c_.imap.host + ":" +
                              std::to_string(c_.imap.port) + mailbox_path(e_.h, mailbox);
      curl_easy_setopt(e_.h, CURLOPT_URL, url.c_str());
    }
    std::string body, hdr;
    curl_easy_setopt(e_.h, CURLOPT_CUSTOMREQUEST, command.c_str());
    curl_easy_setopt(e_.h, CURLOPT_WRITEFUNCTION, on_write);
    curl_easy_setopt(e_.h, CURLOPT_WRITEDATA, &body);
    // libcurl hands every server reply line (FETCH literals included) to the header callback;
    // the body only repeats some untagged lines (LIST/STATUS/SEARCH) and never carries FETCH
    // data. The header channel alone is the complete, duplicate-free reply.
    curl_easy_setopt(e_.h, CURLOPT_HEADERFUNCTION, on_write);
    curl_easy_setopt(e_.h, CURLOPT_HEADERDATA, &hdr);
    CURLcode rc = curl_easy_perform(e_.h);
    if (rc != CURLE_OK) throw Error(classify(rc, e_.last_reply), describe(rc, e_));
    return literal_body ? std::move(body) : std::move(hdr);
  }

  std::vector<int64_t> search(const std::string& mailbox, const std::string& command) {
    std::vector<int64_t> uids;
    std::istringstream in(imap(mailbox, command));
    std::string line;
    while (std::getline(in, line)) {
      if (line.rfind("* SEARCH", 0) != 0) continue;
      std::istringstream nums(line.substr(8));
      int64_t u;
      while (nums >> u) uids.push_back(u);
    }
    return uids;
  }

  // \Junk special-use folder, else a conventionally named one ("&V4NXPpCuTvY-" is 垃圾邮件 in modified UTF-7).
  std::string junk_folder() {
    std::istringstream in(imap("", "LIST \"\" \"*\""));
    std::string line, by_name;
    static const std::regex list_re(R"re(^\* LIST \(([^)]*)\) (?:"[^"]*"|NIL) (?:"((?:[^"\\]|\\.)*)"|(\S+)))re");
    static const std::set<std::string> names = {"junk", "spam", "junk e-mail", "junk email", "bulk mail", "[gmail]/spam", "&v4nxppcutvy-"};
    while (std::getline(in, line)) {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      std::smatch m;
      if (!std::regex_search(line, m, list_re)) continue;
      const std::string name = m[2].matched ? std::string(m[2]) : std::string(m[3]);
      if (lower(m[1]).find("\\junk") != std::string::npos) return name;
      if (by_name.empty() && names.count(lower(name))) by_name = name;
    }
    return by_name;
  }

  void store(const std::vector<std::string>& refs, const std::string& flags, const std::string& mailbox) {
    if (refs.empty()) return;
    for (size_t i = 0; i < refs.size(); i += 100) {
      std::string set;
      for (size_t k = i; k < std::min(refs.size(), i + 100); ++k) set += (set.empty() ? "" : ",") + refs[k];
      imap(mailbox, "UID STORE " + set + " " + flags);
    }
  }

  Easy e_;                            // persistent IMAP session: every imap() reuses this connection
  std::recursive_mutex imap_mu_;      // fetch_new holds it across direct performs; imap() locks per command
  std::mutex mu_;
  std::set<std::string> unseen_;
  std::chrono::steady_clock::time_point folder_scan_at_{};  // epoch → first pull scans immediately
};
}  // namespace
std::unique_ptr<Receiver> make_receiver(const Config& c, Auth auth) {
  return std::make_unique<ImapReceiver>(c, std::move(auth));
}

}  // namespace od::mail
#endif
