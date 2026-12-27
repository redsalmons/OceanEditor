#include "od_engine.hpp"

#include <algorithm>
#include <optional>
#include <regex>
#include <set>

#include "od_cert.hpp"
#include "od_crypto.hpp"

namespace od {

namespace {
const std::string kLocalAad = "OD1-LOCAL";

// One envelope_update mail re-supplies DEKs for many revisions at once; keep each mail small enough for strict
// servers (a wrapped DEK entry is only a few hundred bytes, so hundreds of updates still fit).
constexpr size_t kEnvelopeUpdateMaxBytes = 512 * 1024;

// Plaintext cap per part mail. Encryption, framing, the recipient slots and Base64 add well under 1 MiB,
// so every emitted mail stays below proto::kMaxMailBytes (5 MiB) even with the maximum recipient count.
constexpr size_t kPartPlain = 3 * 1024 * 1024;
// Pairing handshakes complete in minutes. A raw 'pending' pairing that was never engaged past this
// age is a dead hello (stale mailbox history) and drops out of the devices list and pending count.
constexpr int64_t kStalePairingSecs = 7 * 86400;

std::string utf8_prefix(const std::string& s, size_t max_codepoints) {
  size_t i = 0, n = 0;
  while (i < s.size() && n < max_codepoints) {
    unsigned char c = (unsigned char)s[i];
    i += c < 0x80 ? 1 : (c >> 5) == 6 ? 2 : (c >> 4) == 14 ? 3 : 4;
    ++n;
  }
  return s.substr(0, std::min(i, s.size()));
}

std::string collapse_ws(std::string s) {
  for (char& c : s)
    if (c == '\n' || c == '\r' || c == '\t') c = ' ';
  return s;
}

std::pair<int, int> todo_counts(const std::string& body) {
  int total = 0, done = 0;
  size_t pos = 0;
  while (pos <= body.size()) {
    size_t nl = body.find('\n', pos);
    std::string line = body.substr(pos, nl == std::string::npos ? std::string::npos : nl - pos);
    pos = nl == std::string::npos ? body.size() + 1 : nl + 1;
    size_t i = line.find_first_not_of(" \t");
    if (i == std::string::npos || line.size() < i + 6) continue;
    if ((line[i] == '-' || line[i] == '*') && line[i + 1] == ' ' && line[i + 2] == '[' && line[i + 4] == ']') {
      if (line[i + 3] == ' ') ++total;
      else if (line[i + 3] == 'x' || line[i + 3] == 'X') ++total, ++done;
    }
  }
  return {total, done};
}

std::string lower_ascii(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return (char)std::tolower(c); });
  return s;
}

std::string new_dairy_id() {
  std::string d = rfc3339_now();
  return "note_" + d.substr(0, 4) + d.substr(5, 2) + d.substr(8, 2) + "_" + random_hex(4);
}
}  // namespace

// ---------------------------------------------------------------------------------------------------------------------
// MemoryMailbox
// ---------------------------------------------------------------------------------------------------------------------
namespace {
std::mutex g_registry_mu;
std::map<std::string, std::shared_ptr<void>>& registry() {
  static std::map<std::string, std::shared_ptr<void>> r;
  return r;
}
}  // namespace

MemoryMailbox::MemoryMailbox(const std::string& name) : name_(name) {
  std::lock_guard<std::mutex> lk(g_registry_mu);
  auto& slot = registry()[name];
  if (!slot) slot = std::make_shared<State>();
  state_ = std::static_pointer_cast<State>(slot);
}

void MemoryMailbox::send(const std::string& raw) {
  std::lock_guard<std::mutex> lk(state_->mu);
  state_->mails.push_back(raw);
}

SendResult MemoryMailbox::send_batch(const std::vector<std::string>& raws) {
  for (const std::string& r : raws) send(r);
  return {raws.size(), "", ""};
}

FetchResult MemoryMailbox::fetch_new(std::string& cursor, const std::set<std::string>& self_ids) {
  std::lock_guard<std::mutex> lk(state_->mu);
  size_t from = cursor.empty() ? 0 : (size_t)std::stoll(cursor);
  FetchResult out;
  static const std::regex mid(R"((?:^|\n)x-msg-id:[ \t]*([^\r\n]+))", std::regex::icase);
  for (size_t i = from; i < state_->mails.size(); ++i) {
    const std::string& raw = state_->mails[i];
    if (raw.empty()) continue;
    std::smatch m;
    const std::string head = raw.substr(0, raw.find("\n\n") == std::string::npos ? raw.size() : raw.find("\n\n"));
    if (!self_ids.empty() && std::regex_search(head, m, mid)) {
      std::string id = m[1].str();
      while (!id.empty() && (id.back() == ' ' || id.back() == '\t')) id.pop_back();
      if (self_ids.count(id)) {
        out.self.push_back({std::to_string(i), id});
        continue;
      }
    }
    out.mails.push_back({std::to_string(i), raw});
  }
  cursor = std::to_string(state_->mails.size());
  return out;
}

void MemoryMailbox::swap_messages(size_t a, size_t b) {
  std::lock_guard<std::mutex> lk(state_->mu);
  std::swap(state_->mails.at(a), state_->mails.at(b));
}

void MemoryMailbox::expunge_all() {
  std::lock_guard<std::mutex> lk(state_->mu);
  for (std::string& m : state_->mails) m.clear();
}

size_t MemoryMailbox::size() const {
  std::lock_guard<std::mutex> lk(state_->mu);
  return state_->mails.size();
}

void MemoryMailbox::clear_all() {
  std::lock_guard<std::mutex> lk(g_registry_mu);
  registry().clear();
}

// ---------------------------------------------------------------------------------------------------------------------
// Construction, schema, local sealing
// ---------------------------------------------------------------------------------------------------------------------
Engine::Engine(const std::string& db_path, Identity identity, EngineOptions options)
    : db_(db_path, options.db_key), id_(std::move(identity)), opt_(std::move(options)) {
  create_schema();
  proto::DeviceRecord self;
  self.serial_no = id_.serial_no();
  self.account_id = id_.account_id;
  self.device_name = id_.device_name;
  self.cert_fp = id_.cert_fp();
  self.dev_cert = id_.dev_cert;
  self.ca_cert = id_.ca_cert;
  self.enc_pub = id_.enc_pub;
  pairing_fp_ = wire::pairing_fingerprint(cert::parse(id_.dev_cert).ed25519_pub, id_.enc_pub);
  upsert_device(self, "trusted");
  if (meta_get("links_v1") != "1") {
    rebuild_all_note_links();
    meta_set("links_v1", "1");
  }
  if (meta_get("announced") != id_.cert_fp()) {
    announce();
    meta_set("announced", id_.cert_fp());
  }
}

void Engine::set_transport(std::shared_ptr<Transport> t) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  transport_ = std::move(t);
  db_.q("DELETE FROM meta WHERE k='send_paused'");  // new account settings or credentials: resume the queue
  // The IMAP fetch cursor is only meaningful for the mailbox it came from; never carry it over to another account.
  const std::string id = transport_ ? transport_->id() : "";
  if (uses_wire() && (meta_get("wire_discovery") != id || meta_get("transport") != id)) {
    Tx tx(db_);
    queue_pair_packet(wire::make_hello(id_));
    meta_set("wire_discovery", id);
    tx.commit();
  }
  if (meta_get("transport", "") != id) {
    db_.q("DELETE FROM meta WHERE k LIKE 'cursor:%'");
    meta_set("transport", id);
    // 'accepted'/'verified' only mean delivered to the previous mailbox; requeue them so the new one
    // actually receives them (e.g. the device announce first flushed to the demo mailbox).
    db_.q("UPDATE outbox SET state='pending', sent=0, attempts=0, next_retry_at=0, last_error=NULL "
          "WHERE state IN ('accepted','verified','submitting') AND NOT (type='pair_identity' AND "
          "corr_id IN (SELECT 'pair:'||fp FROM pairings WHERE revoked))");
  }
}

void Engine::purge_mail_state() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  // Everything below is scoped to the mailbox that carried it — meaningless for any other account.
  // Identity data is deliberately kept: notes, deks, envelopes, devices, pairings, endorsements and
  // merged revisions belong to the workspace, not to the transport.
  db_.exec(R"SQL(
DELETE FROM outbox;
DELETE FROM raw_messages;
DELETE FROM pending;
DELETE FROM locked_mail;
DELETE FROM mail_keys;
DELETE FROM key_requests;
DELETE FROM late_join;
DELETE FROM late_join_sent;
DELETE FROM announces;
DELETE FROM approvals;
DELETE FROM chunks;
DELETE FROM meta WHERE k LIKE 'cursor:%';
DELETE FROM meta WHERE k='send_paused';
DELETE FROM meta WHERE k='transport';
)SQL");
}

void Engine::create_schema() {
  db_.exec(R"SQL(
CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS devices(
  serial_no TEXT PRIMARY KEY, account_id TEXT NOT NULL, device_name TEXT NOT NULL, dev_cert TEXT NOT NULL, ca_cert TEXT NOT NULL,
  enc_pub TEXT NOT NULL, cert_fp TEXT NOT NULL, trust TEXT NOT NULL, first_seen INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS endorsements(
  target_serial TEXT NOT NULL, by_serial TEXT NOT NULL, entry TEXT NOT NULL, PRIMARY KEY(target_serial, by_serial));
CREATE TABLE IF NOT EXISTS pairings(
  fp TEXT PRIMARY KEY, enc_pub TEXT NOT NULL, first_seen INTEGER NOT NULL,
  hello_seen INTEGER NOT NULL DEFAULT 0, checked INTEGER NOT NULL DEFAULT 0, revoked INTEGER NOT NULL DEFAULT 0,
  identity_payload TEXT, bound_serial TEXT UNIQUE);
CREATE TABLE IF NOT EXISTS approvals(fp TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS wire_revocations(serial_no TEXT PRIMARY KEY, fp TEXT NOT NULL, raw TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS raw_messages(
  message_id TEXT PRIMARY KEY, type TEXT NOT NULL, status TEXT NOT NULL, reason TEXT, received_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS pending(message_id TEXT PRIMARY KEY, raw TEXT NOT NULL, sender TEXT NOT NULL, reason TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS revisions(
  dairy_id TEXT NOT NULL, rev INTEGER NOT NULL, sender TEXT NOT NULL, corr_id TEXT NOT NULL, message_id TEXT NOT NULL,
  hdr TEXT NOT NULL, shell TEXT NOT NULL, base_rev INTEGER NOT NULL, state TEXT NOT NULL, reason TEXT, kind TEXT,
  revision_sha256 TEXT, plain_enc TEXT, received_at INTEGER NOT NULL, PRIMARY KEY(dairy_id, rev, sender, corr_id));
CREATE TABLE IF NOT EXISTS chunks(
  sender TEXT NOT NULL, corr_id TEXT NOT NULL, chunk_id TEXT NOT NULL, idx INTEGER NOT NULL, total INTEGER NOT NULL,
  hdr TEXT NOT NULL, shell TEXT NOT NULL, PRIMARY KEY(sender, corr_id, chunk_id));
CREATE TABLE IF NOT EXISTS envelopes(
  origin TEXT NOT NULL, corr_id TEXT NOT NULL, target TEXT NOT NULL, wrapper TEXT NOT NULL, entry TEXT NOT NULL,
  PRIMARY KEY(origin, corr_id, target));
CREATE TABLE IF NOT EXISTS deks(origin TEXT NOT NULL, corr_id TEXT NOT NULL, dairy_id TEXT NOT NULL, rev INTEGER NOT NULL,
  dek_enc TEXT NOT NULL, PRIMARY KEY(origin, corr_id));
CREATE TABLE IF NOT EXISTS notes(
  dairy_id TEXT PRIMARY KEY, content_enc TEXT NOT NULL, pinned INTEGER NOT NULL, deleted INTEGER NOT NULL,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, rev INTEGER NOT NULL, base_rev INTEGER NOT NULL,
  dirty INTEGER NOT NULL, conflict INTEGER NOT NULL DEFAULT 0,
  title TEXT NOT NULL DEFAULT '', folder TEXT NOT NULL DEFAULT '', content_type TEXT NOT NULL DEFAULT 'markdown',
  todo_total INTEGER NOT NULL DEFAULT 0, todo_done INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS note_tags(dairy_id TEXT NOT NULL, tag TEXT NOT NULL, PRIMARY KEY(dairy_id, tag));
CREATE INDEX IF NOT EXISTS note_tags_tag ON note_tags(tag);
CREATE TABLE IF NOT EXISTS outbox(
  id INTEGER PRIMARY KEY AUTOINCREMENT, message_id TEXT UNIQUE NOT NULL, dairy_id TEXT NOT NULL, corr_id TEXT NOT NULL,
  raw TEXT NOT NULL, created_at INTEGER NOT NULL, sent INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS late_join(
  requester TEXT NOT NULL, origin TEXT NOT NULL, corr_id TEXT NOT NULL, dairy_id TEXT NOT NULL, rev INTEGER NOT NULL,
  handled INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(requester, origin, corr_id));
CREATE TABLE IF NOT EXISTS late_join_sent(origin TEXT NOT NULL, corr_id TEXT NOT NULL, PRIMARY KEY(origin, corr_id));
CREATE TABLE IF NOT EXISTS announces(serial_no TEXT PRIMARY KEY, raw TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS mail_keys(msgid TEXT PRIMARY KEY, key_enc TEXT NOT NULL, dairy_id TEXT NOT NULL,
  origin TEXT NOT NULL, corr_id TEXT NOT NULL, is_envelope INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS locked_mail(msgid TEXT PRIMARY KEY, raw TEXT NOT NULL, peers TEXT NOT NULL DEFAULT '');
CREATE TABLE IF NOT EXISTS key_requests(target TEXT NOT NULL, request TEXT NOT NULL, msgid TEXT NOT NULL,
  answered INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(target,request,msgid));
CREATE TABLE IF NOT EXISTS note_links(
  src TEXT NOT NULL, raw TEXT NOT NULL, alias TEXT NOT NULL DEFAULT '', dst TEXT NOT NULL DEFAULT '',
  cnt INTEGER NOT NULL DEFAULT 1);
CREATE INDEX IF NOT EXISTS note_links_dst ON note_links(dst);
)SQL");
  // Send queue columns (v1.6). Older databases gain them in place; `sent` is kept for compatibility only.
  std::set<std::string> cols;
  for (const json& c : db_.q("PRAGMA table_info(outbox)")) cols.insert(c["name"].get<std::string>());
  const std::pair<const char*, const char*> added[] = {
      {"type", "TEXT NOT NULL DEFAULT ''"},       {"rev", "INTEGER NOT NULL DEFAULT 0"},
      {"chunk_index", "INTEGER NOT NULL DEFAULT 0"}, {"size", "INTEGER NOT NULL DEFAULT 0"},
      {"state", "TEXT NOT NULL DEFAULT 'pending'"}, {"attempts", "INTEGER NOT NULL DEFAULT 0"},
      {"next_retry_at", "INTEGER NOT NULL DEFAULT 0"}, {"last_error", "TEXT"}, {"accepted_at", "INTEGER"}, {"wire_receipt", "TEXT"},
      {"wire_msgid", "TEXT"}};
  for (const auto& [name, decl] : added)
    if (!cols.count(name)) db_.exec(std::string("ALTER TABLE outbox ADD COLUMN ") + name + " " + decl);
  if (!cols.count("state")) db_.exec("UPDATE outbox SET state='accepted' WHERE sent=1");
  db_.exec("CREATE INDEX IF NOT EXISTS outbox_receipt ON outbox(wire_receipt) WHERE wire_receipt IS NOT NULL");
  std::set<std::string> rcols;
  for (const json& c : db_.q("PRAGMA table_info(revisions)")) rcols.insert(c["name"].get<std::string>());
  if (!rcols.count("resolved_heads")) db_.exec("ALTER TABLE revisions ADD COLUMN resolved_heads TEXT");
  // note_links holds plaintext raw/alias again (metadata columns are plaintext for indexed retrieval;
  // whole-DB encryption is the long-term plan). meta_enc-era tables are dropped and rebuilt.
  std::set<std::string> lcols;
  for (const json& c : db_.q("PRAGMA table_info(note_links)")) lcols.insert(c["name"].get<std::string>());
  if (lcols.count("meta_enc") || !lcols.count("raw")) {
    db_.exec("DROP TABLE note_links");
    db_.exec("CREATE TABLE note_links(src TEXT NOT NULL, raw TEXT NOT NULL, alias TEXT NOT NULL DEFAULT '', dst TEXT NOT NULL DEFAULT '', cnt INTEGER NOT NULL DEFAULT 1)");
    db_.exec("CREATE INDEX IF NOT EXISTS note_links_dst ON note_links(dst)");
    db_.q("DELETE FROM meta WHERE k='links_v1'");
  }
  // Plaintext metadata columns on notes: older databases gain them in place and backfill from content.
  std::set<std::string> ncols;
  for (const json& c : db_.q("PRAGMA table_info(notes)")) ncols.insert(c["name"].get<std::string>());
  if (!ncols.count("title") || !ncols.count("todo_total")) {
    if (!ncols.count("title")) db_.exec("ALTER TABLE notes ADD COLUMN title TEXT NOT NULL DEFAULT ''");
    if (!ncols.count("folder")) db_.exec("ALTER TABLE notes ADD COLUMN folder TEXT NOT NULL DEFAULT ''");
    if (!ncols.count("content_type")) db_.exec("ALTER TABLE notes ADD COLUMN content_type TEXT NOT NULL DEFAULT 'markdown'");
    if (!ncols.count("todo_total")) db_.exec("ALTER TABLE notes ADD COLUMN todo_total INTEGER NOT NULL DEFAULT 0");
    if (!ncols.count("todo_done")) db_.exec("ALTER TABLE notes ADD COLUMN todo_done INTEGER NOT NULL DEFAULT 0");
    for (const json& row : db_.q("SELECT dairy_id, content_enc FROM notes")) {
      const json c = local_open(row["content_enc"]);
      set_note_meta_cols(row["dairy_id"], c);
    }
  }
  // summary is intentionally not stored: it would leak the first 80 chars of the body. Drop it if present.
  if (ncols.count("summary")) db_.exec("ALTER TABLE notes DROP COLUMN summary");
}

std::string Engine::local_seal(const json& j) {
  Bytes nonce = random_bytes(crypto::kXNonceLen);
  Bytes ct = crypto::xchacha_seal(id_.local_key, nonce, to_bytes(kLocalAad), to_bytes(j.dump()));
  Bytes all = nonce;
  all.insert(all.end(), ct.begin(), ct.end());
  return b64_encode(all);
}

void Engine::set_note_meta_cols(const std::string& dairy_id, const json& c) {
  const std::string body = c.value("body", "");
  auto [total, done] = todo_counts(body);
  db_.q("UPDATE notes SET title=?, folder=?, content_type=?, todo_total=?, todo_done=? WHERE dairy_id=?",
        {c.value("title", ""), c.value("folder", ""), c.value("content_type", "markdown"), total, done, dairy_id});
  db_.q("DELETE FROM note_tags WHERE dairy_id=?", {dairy_id});
  for (const json& t : c.value("tags", json::array()))
    db_.q("INSERT OR IGNORE INTO note_tags(dairy_id, tag) VALUES(?,?)", {dairy_id, t.get<std::string>()});
}

json Engine::local_open(const std::string& s) {
  Bytes all = b64_decode(s);
  Bytes nonce(all.begin(), all.begin() + crypto::kXNonceLen), ct(all.begin() + crypto::kXNonceLen, all.end());
  return json::parse(to_str(crypto::xchacha_open(id_.local_key, nonce, to_bytes(kLocalAad), ct)));
}

std::string Engine::meta_get(const std::string& k, const std::string& def) {
  auto r = db_.q("SELECT v FROM meta WHERE k=?", {k});
  return r.empty() ? def : r[0]["v"].get<std::string>();
}

void Engine::meta_set(const std::string& k, const std::string& v) {
  db_.q("INSERT INTO meta(k,v) VALUES(?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", {k, v});
}

// ---------------------------------------------------------------------------------------------------------------------
// Devices and trust
// ---------------------------------------------------------------------------------------------------------------------
std::optional<Engine::Dev> Engine::device(const std::string& serial) {
  auto r = db_.q("SELECT * FROM devices WHERE serial_no=?", {serial});
  if (r.empty()) return std::nullopt;
  const json& j = r[0];
  Dev d;
  d.serial_no = j["serial_no"];
  d.account_id = j["account_id"];
  d.device_name = j["device_name"];
  d.cert_fp = j["cert_fp"];
  d.trust = j["trust"];
  d.dev_cert = b64_decode(j["dev_cert"]);
  d.ca_cert = b64_decode(j["ca_cert"]);
  d.enc_pub = b64_decode(j["enc_pub"]);
  d.dev_pub = cert::parse(d.dev_cert).ed25519_pub;
  return d;
}

void Engine::upsert_device(const proto::DeviceRecord& r, const std::string& trust) {
  db_.q(R"SQL(INSERT INTO devices(serial_no,account_id,device_name,dev_cert,ca_cert,enc_pub,cert_fp,trust,first_seen)
VALUES(?,?,?,?,?,?,?,?,?)
ON CONFLICT(serial_no) DO UPDATE SET account_id=excluded.account_id, device_name=excluded.device_name,
 dev_cert=excluded.dev_cert, ca_cert=excluded.ca_cert, enc_pub=excluded.enc_pub, cert_fp=excluded.cert_fp)SQL",
        {r.serial_no, r.account_id, r.device_name, b64_encode(r.dev_cert), b64_encode(r.ca_cert), b64_encode(r.enc_pub), r.cert_fp, trust,
         now_unix()});
}

bool Engine::reevaluate_trust() {
  bool any = false, changed = true;
  while (changed) {
    changed = false;
    for (const json& d : db_.q("SELECT serial_no, cert_fp, enc_pub FROM devices WHERE trust='pending'")) {
      for (const json& e : db_.q("SELECT e.entry FROM endorsements e JOIN devices b ON b.serial_no=e.by_serial AND b.trust='trusted' "
                                 "WHERE e.target_serial=?", {d["serial_no"]})) {
        json entry = json::parse(e["entry"].get<std::string>());
        if (entry["target_cert_fp"] == d["cert_fp"] && entry["target_enc_pk"] == d["enc_pub"]) {
          auto peer = device(d["serial_no"]);
          const auto fp = wire::pairing_fingerprint(peer->dev_pub, peer->enc_pub);
          if (!db_.q("SELECT 1 FROM pairings WHERE fp=? AND revoked", {fp}).empty()) continue;
          db_.q("UPDATE devices SET trust='trusted' WHERE serial_no=?", {d["serial_no"]});
          db_.q("UPDATE pairings SET bound_serial=?,identity_payload=NULL WHERE fp=?", {d["serial_no"], fp});
          if (uses_wire()) resend_history(d["serial_no"]);
          changed = any = true;
          break;
        }
      }
    }
  }
  return any;
}

void Engine::retry_pending() {
  for (const json& p : db_.q("SELECT message_id, raw FROM pending")) {
    proto::Message m = proto::from_rfc822(p["raw"].get<std::string>());
    db_.q("DELETE FROM pending WHERE message_id=?", {p["message_id"]});
    std::string status = handle(m, p["raw"]);
    if (status == "pending_sender" || status == "pending_trust")
      db_.q("INSERT OR REPLACE INTO pending(message_id,raw,sender,reason) VALUES(?,?,?,?)", {p["message_id"], p["raw"], m.get("SERIAL-NO"), status});
    db_.q("UPDATE raw_messages SET status=? WHERE message_id=?", {status, p["message_id"]});
  }
}

json Engine::devices() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json out = json::array();
  for (const json& d : db_.q("SELECT d.serial_no, d.account_id, d.device_name, d.cert_fp, d.trust, d.first_seen, p.fp AS pairing_fp "
                             "FROM devices d LEFT JOIN pairings p ON p.bound_serial=d.serial_no ORDER BY d.first_seen, d.serial_no")) {
    json j = d;
    if (uses_wire() && d["trust"] == "pending") continue; // encrypted identity alone is not a checked hello
    j["is_self"] = d["serial_no"] == id_.serial_no();
    out.push_back(j);
  }
  for (const json& p : db_.q("SELECT NULL AS serial_no, NULL AS device_name, fp AS pairing_fp, 'pair:'||fp AS pairing_id, first_seen, "
                             "CASE WHEN revoked THEN 'revoked' WHEN checked THEN 'awaiting_identity' ELSE 'pending' END AS trust "
                             // An approval elsewhere hides pairings we cannot complete (proof went only to the
                             // approver); a pairing already holding the peer's identity proof always stays
                             // visible — it is awaiting our own confirmation, and a stale approval must not
                             // hide it forever.
                             "FROM pairings WHERE hello_seen AND bound_serial IS NULL "
                             "AND (checked OR identity_payload IS NOT NULL OR "
                             "(fp NOT IN (SELECT fp FROM approvals) AND first_seen > ?)) "
                             "ORDER BY first_seen, fp", {now_unix() - kStalePairingSecs})) out.push_back(p);
  return out;
}

void Engine::device_approve(const std::string& serial) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  if (serial.rfind("pair:", 0) == 0) return confirm_pair(serial.substr(5));
  if (uses_wire()) throw Error("PAIRING_REQUIRED", "check the pairing fingerprint");
  auto d = device(serial);
  if (!d) throw Error("UNKNOWN_DEVICE", "no such device");
  if (d->trust == "revoked") throw Error("DEVICE_REVOKED", "device was revoked");
  proto::DeviceRecord rec;
  rec.serial_no = d->serial_no;
  rec.cert_fp = d->cert_fp;
  rec.enc_pub = d->enc_pub;
  db_.q("UPDATE devices SET trust='trusted' WHERE serial_no=?", {serial});
  db_.q("INSERT OR REPLACE INTO endorsements(target_serial, by_serial, entry) VALUES(?,?,?)",
        {serial, id_.serial_no(), proto::make_endorsement(id_, rec).dump()});
  reevaluate_trust();
  announce();
  retry_pending();
  process_late_join();
  resend_history(serial);
}

void Engine::device_revoke(const std::string& serial) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  if (serial.rfind("pair:", 0) == 0) {
    auto rows = db_.q("SELECT bound_serial FROM pairings WHERE fp=?", {serial.substr(5)});
    if (rows.empty()) throw Error("UNKNOWN_DEVICE", "unknown pairing fingerprint");
    if (!rows[0]["bound_serial"].is_null()) return device_revoke(rows[0]["bound_serial"]);
    Tx tx(db_);
    db_.q("UPDATE pairings SET revoked=1, identity_payload=NULL WHERE fp=?", {serial.substr(5)});
    db_.q("UPDATE outbox SET state='cancelled' WHERE corr_id=? AND state IN ('pending','submitting')", {serial});
    tx.commit();
    return;
  }
  if (serial == id_.serial_no()) throw Error("CANNOT_REVOKE_SELF", "the local device cannot be revoked");
  auto peer = device(serial);
  if (!peer) throw Error("UNKNOWN_DEVICE", "no such device");
  if (peer->trust == "revoked") return;
  Tx tx(db_);
  auto fp = wire::pairing_fingerprint(peer->dev_pub, peer->enc_pub);
  if (uses_wire()) {
    auto m = new_message(proto::kDeviceRevoke);
    proto::plain_payload(m, {{"target", serial}, {"fp", fp}});
    enqueue(m, "", "");
    accept_revocation(m);
  } else {
    exclude_peer(serial, fp);
  }
  tx.commit();
}

// ---------------------------------------------------------------------------------------------------------------------
// Outgoing messages
// ---------------------------------------------------------------------------------------------------------------------
proto::Message Engine::new_message(const std::string& type, const std::string& dairy_id, int64_t rev, const std::string& corr) {
  return proto::make_message(opt_.mail_address, opt_.mailbox_address, type, id_.serial_no(), dairy_id, rev, corr);
}

void Engine::enqueue(proto::Message& m, const std::string& dairy_id, const std::string& corr) {
  if (!m.binary()) proto::sign(m, id_.dev_secret);  // body mails are bound by the signed envelope instead
  queue_mail(m, dairy_id, corr);
}

// Queues `m` as is: relayed mails keep their origin's signature.
void Engine::queue_mail(const proto::Message& m, const std::string& dairy_id, const std::string& corr) {
  const std::string raw = proto::to_rfc822(m);
  const std::string rev = m.get("REV"), chunk = m.get("CHUNK");
  db_.q("INSERT INTO outbox(message_id,dairy_id,corr_id,raw,created_at,type,rev,chunk_index,size,state) VALUES(?,?,?,?,?,?,?,?,?,'pending')",
        {m.message_id, dairy_id, corr, raw, now_unix(), m.type(), rev.empty() ? 0 : std::stoll(rev),
         chunk.empty() ? 0 : std::stoll(chunk), (int64_t)raw.size()});
}

void Engine::announce() {
  json endorsements = json::array();
  for (const json& e : db_.q("SELECT e.entry FROM endorsements e JOIN devices d ON d.serial_no=e.target_serial "
                             "WHERE e.by_serial=? AND d.trust='trusted'", {id_.serial_no()}))
    endorsements.push_back(json::parse(e["entry"].get<std::string>()));
  proto::Message m = new_message(proto::kPubkeyAnnounce);
  proto::plain_payload(m, proto::make_pubkey_announce(id_, endorsements));
  enqueue(m, "", "");
  db_.q("INSERT INTO raw_messages(message_id,type,status,received_at) VALUES(?,?,?,?)", {m.message_id, m.type(), "own", now_unix()});
}

void Engine::commit_note(const json& row) {
  const std::string dairy_id = row["dairy_id"];
  json content = local_open(row["content_enc"]);
  const bool tombstone = row["deleted"].get<int64_t>() != 0;
  int64_t max_rev = 0;
  auto mr = db_.q("SELECT MAX(rev) AS m FROM revisions WHERE dairy_id=?", {dairy_id});
  if (!mr.empty() && !mr[0]["m"].is_null()) max_rev = mr[0]["m"];
  const int64_t rev = std::max<int64_t>(max_rev, row["rev"]) + 1;
  const int64_t base_rev = row["base_rev"];
  const std::string corr = "corr_" + random_hex(8);
  Bytes dek = random_bytes(32);
  const std::string body = tombstone ? "" : content["body"].get<std::string>();
  const std::string content_sha = sha256_hex(body);

  json meta = {{"schema_version", 1},
               {"payload_kind", tombstone ? "tombstone" : "content"},
               {"dairy_id", dairy_id},
               {"rev", rev},
               {"base_rev", base_rev},
               {"sender_serial_no", id_.serial_no()},
               {"title", content["title"]},
               {"content_type", content["content_type"]},
               {"created_at", rfc3339(row["created_at"])},
               {"updated_at", rfc3339(row["updated_at"])},
               {"content_sha256", content_sha},
               {"meta", {{"folder", content["folder"]}, {"tags", content["tags"]}, {"pinned", row["pinned"].get<int64_t>() != 0}}}};

  if (tombstone) {
    int64_t t = now_unix();
    meta["deleted_at"] = rfc3339(t);
    meta["retain_until"] = rfc3339(t + (int64_t)opt_.tombstone_retain_days * 86400);
  } else {
    meta["body"] = body;
  }
  // Heads visible at commit time are superseded by this revision (conflict resolution or normal commit):
  // every fork head plus the currently visible winner itself. Declare the transitive closure, not just
  // the direct heads: a superseded revision's mails may be dropped below or lost on the wire, and the
  // receiver must still cover the resulting base-chain gap by sha or it flags a phantom conflict.
  json heads = json::array();
  for (const std::string& s : head_shas(dairy_id)) heads.push_back(s);
  auto top = db_.q("SELECT revision_sha256 FROM revisions WHERE dairy_id=? AND state='ready' ORDER BY rev DESC, sender DESC, revision_sha256 DESC LIMIT 1", {dairy_id});
  if (!top.empty() && top[0]["revision_sha256"].is_string()) heads.push_back(top[0]["revision_sha256"].get<std::string>());
  std::set<std::string> declared;
  std::vector<std::string> walk;
  for (const auto& h : heads) walk.push_back(h.get<std::string>());
  while (!walk.empty()) {
    const std::string sha = walk.back();
    walk.pop_back();
    if (!declared.insert(sha).second) continue;
    for (const auto& r : db_.q("SELECT resolved_heads FROM revisions WHERE dairy_id=? AND revision_sha256=?", {dairy_id, sha}))
      if (r["resolved_heads"].is_string())
        for (const auto& inner : json::parse(r["resolved_heads"].get<std::string>()))
          if (!declared.count(inner.get<std::string>())) walk.push_back(inner.get<std::string>());
  }
  meta["resolved_heads"] = json(declared);

  json entries = json::array();
  for (const json& d : db_.q("SELECT serial_no, enc_pub FROM devices WHERE trust='trusted' ORDER BY serial_no"))
    entries.push_back(proto::wrap_dek_entry(dek, b64_decode(d["enc_pub"]), d["serial_no"], dairy_id, rev, corr, id_.serial_no()));
  proto::Message env = new_message(proto::kEnvelopeCode, dairy_id, rev, corr);
  env.h["BASE-REV"] = std::to_string(base_rev);
  proto::seal_envelope(env, dek, meta, entries);

  // A diary whose single mail would exceed kMaxMailBytes is split into part mails. The outer X-MSG-ID of
  // every part is preassigned (random_hex) so the envelope — queued first — lists all of them in meta.parts.
  std::vector<proto::Message> part_mails;
  if (!tombstone) {
    const int64_t recipients = db_.q("SELECT COUNT(DISTINCT enc_pub) AS c FROM devices WHERE trust='trusted'")[0]["c"].get<int64_t>();
    // pack_message/to_rfc822 themselves refuse oversized payloads, so estimate rather than serialise.
    const size_t meta_ct = b64_decode(env.shell.at("meta").get<std::string>()).size();
    size_t single;
    if (uses_wire()) {
      single = wire::sealed_mail_size(meta_ct + 4096, (size_t)recipients, opt_.mail_address);
    } else {
      try { single = proto::to_rfc822(env).size(); }
      catch (const Error& e) {
        if (e.code != "MAIL_TOO_LARGE") throw;
        single = proto::kMaxMailBytes + 1;
      }
    }
    if (single > proto::kMaxMailBytes) {
      const size_t total = (body.size() + kPartPlain - 1) / kPartPlain;
      json parts = json::array();
      for (size_t i = 0; i < total; ++i) {
        Bytes piece(body.begin() + i * kPartPlain, body.begin() + std::min(body.size(), (i + 1) * kPartPlain));
        proto::Message chunk = new_message(proto::kMailChunk, dairy_id, rev, corr);
        chunk.h["CHUNK-ID"] = random_hex(16);  // reused as this part's outer X-MSG-ID in outgoing_wire
        chunk.h["CHUNK"] = std::to_string(i + 1);
        chunk.h["CHUNK-TOTAL"] = std::to_string(total);
        const std::string zip = proto::seal_chunk(chunk, dek, piece);
        chunk.h["CHUNK-SHA256"] = sha256_hex(chunk.body);
        parts.push_back({{"id", chunk.h["CHUNK-ID"]},
                         {"zip", zip},
                         {"plain_size", (int64_t)piece.size()},
                         {"sha", sha256_hex(piece)}});
        part_mails.push_back(std::move(chunk));
      }
      meta.erase("body");
      meta["parts"] = std::move(parts);
      proto::seal_envelope(env, dek, meta, entries);
    }
  }
  secure_zero(dek);

  Tx tx(db_);
  db_.q("UPDATE notes SET dirty=0 WHERE dairy_id=?", {dairy_id});
  // Queued revisions superseded by this commit are dropped: peers only need the latest state.
  // Only a group whose every revision mail is still pending may be dropped — a revision that partly
  // reached the mailbox must be completed, or peers would hold an envelope without its chunks.
  // DEK updates and pairing proofs in the queue are never touched.
  const auto drop_superseded = [&](const std::string& c) {
    if (db_.q("SELECT 1 FROM outbox WHERE corr_id=? AND type IN ('mail_chunk','envelope_code') AND state<>'pending'", {c}).empty())
      db_.q("DELETE FROM outbox WHERE corr_id=? AND state='pending' AND type IN ('mail_chunk','envelope_code')", {c});
  };
  for (const std::string& sha : heads.get<std::vector<std::string>>())
    for (const auto& r : db_.q("SELECT corr_id FROM revisions WHERE dairy_id=? AND revision_sha256=?", {dairy_id, sha}))
      drop_superseded(r["corr_id"]);
  for (int64_t r = base_rev; r > 0;) {
    auto row = db_.q("SELECT sender, corr_id, base_rev FROM revisions WHERE dairy_id=? AND rev=? ORDER BY (sender=?) DESC LIMIT 1",
                     {dairy_id, r, id_.serial_no()});
    if (row.empty()) break;
    drop_superseded(row[0]["corr_id"]);
    if (row[0]["sender"] != id_.serial_no()) break;  // ancestry switches to another sender's line
    r = row[0]["base_rev"].is_null() ? 0 : row[0]["base_rev"].get<int64_t>();
  }
  enqueue(env, dairy_id, corr);
  std::string status = ingest(proto::to_rfc822(env));
  if (status != "stored") throw Error("SELF_INGEST_FAILED", "own message was not accepted: " + status);
  for (const proto::Message& part : part_mails) {
    queue_mail(part, dairy_id, corr);
    if (ingest(proto::to_rfc822(part)) != "stored") throw Error("SELF_INGEST_FAILED", "own part mail was not accepted");
  }
  tx.commit();
}

json Engine::commit() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  int n = 0;
  for (const json& row : db_.q("SELECT * FROM notes WHERE dirty=1 ORDER BY updated_at")) {
    commit_note(row);
    ++n;
  }
  return {{"committed", n}};
}

namespace {
const int64_t kMaxBackoff = 15 * 60;
const int64_t kMaxRejectBackoff = 60 * 60;
}  // namespace

// Strict FIFO: mails go out in queue order and a failing mail is never skipped; everything behind it waits.
json Engine::flush_outbox() {
  std::lock_guard<std::recursive_mutex> net(net_mu_);
  std::unique_lock<std::recursive_mutex> lk(mu_);
  if (!transport_) throw Error("NO_TRANSPORT", "no mail transport configured");
  const std::shared_ptr<Transport> t = transport_;
  int64_t sent = 0;
  const std::string paused = meta_get("send_paused");
  while (paused.empty() && transport_ == t) {
    auto rows = db_.q("SELECT id, type, raw, size, attempts, next_retry_at FROM outbox WHERE state IN ('pending','submitting') ORDER BY id LIMIT ?",
                      {(int64_t)opt_.batch_count});
    if (rows.empty() || rows[0]["next_retry_at"].get<int64_t>() > now_unix()) break;
    std::vector<std::string> raws;
    std::vector<std::string> receipts, msgids;
    size_t bytes = 0;
    for (const json& r : rows) {
      std::string receipt, msgid, raw;
      try {
        raw = uses_wire() ? outgoing_wire(r, receipt, msgid) : r["raw"].get<std::string>();
      } catch (const std::exception& e) {
        if (!raws.empty()) break;  // submit the valid FIFO prefix before reporting the blocked row
        record_send_error(r, {0, "ENCODING_FAILED", e.what()});
        return {{"sent", sent}, {"queued", db_.q("SELECT COUNT(*) AS c FROM outbox WHERE state IN ('pending','submitting')")[0]["c"]}};
      }
      if (!raws.empty() && bytes + raw.size() > opt_.batch_bytes) break;
      bytes += raw.size();
      raws.push_back(std::move(raw));
      receipts.push_back(std::move(receipt));
      msgids.push_back(std::move(msgid));
    }
    for (size_t i = 0; i < raws.size(); ++i)
      db_.q("UPDATE outbox SET state='submitting', wire_receipt=?, wire_msgid=? WHERE id=?",
            {uses_wire() ? json(receipts[i]) : json(nullptr), uses_wire() ? json(msgids[i]) : json(nullptr), rows[i]["id"]});
    lk.unlock();
    SendResult r = t->send_batch(raws);
    lk.lock();
    for (size_t i = 0; i < r.accepted && i < raws.size(); ++i)
      db_.q("UPDATE outbox SET state='accepted', sent=1, accepted_at=?, last_error=NULL WHERE id=?", {now_unix(), rows[i]["id"]});
    sent += (int64_t)r.accepted;
    for (size_t i = r.accepted; i < raws.size(); ++i) db_.q("UPDATE outbox SET state='pending' WHERE id=?", {rows[i]["id"]});
    if (!r.error.empty()) {
      record_send_error(rows[r.accepted], r);
      break;
    }
    db_.q("DELETE FROM meta WHERE k='send_error'");
  }
  return {{"sent", sent}, {"queued", db_.q("SELECT COUNT(*) AS c FROM outbox WHERE state IN ('pending','submitting')")[0]["c"]}};
}

void Engine::record_send_error(const json& row, const SendResult& r) {
  const int64_t attempts = row["attempts"].get<int64_t>() + 1;
  const bool reject = r.error == "REJECTED" || r.error == "TOO_LARGE" || r.error == "QUOTA";
  const int64_t delay = std::min<int64_t>(int64_t{1} << std::min<int64_t>(attempts - 1, 20), reject ? kMaxRejectBackoff : kMaxBackoff);
  json err = {{"code", r.error}, {"message", r.message}, {"at", now_unix()}, {"next_retry_at", now_unix() + delay}, {"attempts", attempts}};
  auto info = db_.q("SELECT dairy_id FROM outbox WHERE id=?", {row["id"]});
  err["dairy_id"] = info.empty() ? "" : info[0]["dairy_id"];
  db_.q("UPDATE outbox SET attempts=?, next_retry_at=?, last_error=? WHERE id=?", {attempts, now_unix() + delay, err.dump(), row["id"]});
  meta_set("send_error", err.dump());
  if (r.error == "AUTH_FAILED" || r.error == "TLS_FAILED") meta_set("send_paused", r.error);
}

void Engine::retry_now() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  db_.q("UPDATE outbox SET next_retry_at=0 WHERE state IN ('pending','submitting')");
  db_.q("DELETE FROM meta WHERE k='send_paused'");
}

json Engine::push() {
  std::lock_guard<std::recursive_mutex> net(net_mu_);
  json c = commit();
  json f = flush_outbox();
  return {{"committed", c["committed"]}, {"sent", f["sent"]}};
}

// ---------------------------------------------------------------------------------------------------------------------
// Incoming messages
// ---------------------------------------------------------------------------------------------------------------------
std::string Engine::ingest(const std::string& raw) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  std::string message_id = "raw_" + sha256_hex(raw);
  std::string type = "unknown";
  std::string status, reason;
  try {
    proto::Message m = proto::from_rfc822(raw);
    message_id = m.message_id;
    type = m.type();
    if (!db_.q("SELECT 1 FROM raw_messages WHERE message_id=?", {message_id}).empty()) return "duplicate";
    status = handle(m, raw);
    if (status == "pending_sender" || status == "pending_trust") {
      db_.q("INSERT OR REPLACE INTO pending(message_id,raw,sender,reason) VALUES(?,?,?,?)", {message_id, raw, m.get("SERIAL-NO"), status});
    }
  } catch (const Error& e) {
    status = "corrupt";
    reason = e.code + ": " + e.what();
  } catch (const std::exception& e) {
    status = "corrupt";
    reason = std::string("BAD_INPUT: ") + e.what();
  }
  db_.q("INSERT INTO raw_messages(message_id,type,status,reason,received_at) VALUES(?,?,?,?,?)",
        {message_id, type, status, reason.empty() ? json(nullptr) : json(reason), now_unix()});
  return status;
}

std::string Engine::handle(const proto::Message& m, const std::string& raw) {
  const std::string type = m.type();
  if (m.get("VERSION") != "1") return "unsupported_version";
  if (type == proto::kPubkeyAnnounce) return handle_announce(m, raw);

  auto sender = device(m.get("SERIAL-NO"));
  if (!sender) return "pending_sender";
  if (sender->trust == "revoked") return "revoked";
  if (type != proto::kLateJoinReq && sender->trust != "trusted") return "pending_trust";
  if (type == proto::kMailChunk) return handle_mail_chunk(m);  // unsigned; verified against the signed envelope
  if (!proto::verify_signature(m, sender->dev_pub)) throw Error("BAD_SIGNATURE", "message signature does not verify");
  if (type == proto::kDeviceRevoke && uses_wire()) return accept_revocation(m);
  if (uses_wire() && (type == "key_req" || type == "key_bundle")) return handle_key_mail(m);

  if (type == proto::kEnvelopeCode || type == proto::kEnvelopeUpdate) return handle_envelope(m);
  if (type == proto::kLateJoinReq) return handle_late_join(m);
  throw Error("UNKNOWN_TYPE", "unknown X-DAIRY-TYPE: " + type);
}

std::string Engine::handle_announce(const proto::Message& m, const std::string& raw) {
  json payload = proto::read_plain_payload(m);
  proto::DeviceRecord rec = proto::parse_pubkey_announce(payload, now_unix());
  if (rec.serial_no != m.get("SERIAL-NO")) throw Error("SERIAL_NO_MISMATCH", "header serial_no differs from announced serial_no");
  if (!proto::verify_signature(m, rec.dev_pub)) throw Error("BAD_SIGNATURE", "announce signature does not verify");
  auto existing = device(rec.serial_no);
  if (existing && existing->trust == "revoked") return "revoked";
  if (uses_wire() && revoked_binding(rec.serial_no, wire::pairing_fingerprint(rec.dev_pub, rec.enc_pub))) return "revoked";
  if (!db_.q("SELECT 1 FROM pairings WHERE fp=? AND revoked", {wire::pairing_fingerprint(rec.dev_pub, rec.enc_pub)}).empty())
    return "revoked";
  auto pins = db_.q("SELECT fp FROM pairings WHERE bound_serial=?", {rec.serial_no});
  if (!pins.empty() && pins[0]["fp"] != wire::pairing_fingerprint(rec.dev_pub, rec.enc_pub))
    throw Error("PAIRING_MISMATCH", "announced keys differ from checked keys");
  if (existing && existing->account_id != rec.account_id) throw Error("ACCOUNT_MISMATCH", "serial_no already bound to another account");
  upsert_device(rec, existing ? existing->trust : (rec.serial_no == id_.serial_no() ? "trusted" : "pending"));
  // Verified announces are kept verbatim so they can be relayed to devices that never saw them
  // (e.g. a late-joining device whose mailbox copy of the announce was moved or deleted).
  db_.q("INSERT OR REPLACE INTO announces(serial_no,raw) VALUES(?,?)", {rec.serial_no, raw});
  for (const json& e : rec.endorsements) {
    if (e.at("by_serial_no").get<std::string>() != rec.serial_no) throw Error("BAD_ENDORSEMENT", "endorsement not issued by announcing device");
    if (!proto::verify_endorsement(e, rec.dev_pub)) throw Error("BAD_ENDORSEMENT", "endorsement signature does not verify");
    db_.q("INSERT OR REPLACE INTO endorsements(target_serial, by_serial, entry) VALUES(?,?,?)", {e.at("target_serial_no"), rec.serial_no, e.dump()});
  }
  // A device newly trusted through someone's endorsement may receive relayed revisions that this device
  // authored; it can only verify them once it knows this device, so announce again.
  if (reevaluate_trust()) announce();
  // A newly paired device does not know the rest of the group yet. Relay its signed
  // announcement with the same logical ID so other members can match the endorsement.
  if (uses_wire() && rec.serial_no != id_.serial_no() && device(rec.serial_no)->trust == "trusted" &&
      db_.q("SELECT 1 FROM outbox WHERE message_id=?", {m.message_id}).empty())
    queue_mail(m, "", "");
  retry_pending();
  return "stored";
}

std::string Engine::handle_mail_chunk(const proto::Message& m) {
  const std::string sender = m.get("SERIAL-NO"), corr = m.get("CORR-ID");
  if (corr.empty() || m.get("CHUNK-ID").empty() || m.get("ID").empty()) throw Error("BAD_HEADERS", "mail_chunk requires ID, CORR-ID and CHUNK-ID");
  if (sha256_hex(m.body) != m.get("CHUNK-SHA256")) throw Error("CHUNK_HASH_MISMATCH", "CHUNK-SHA256 does not match body");
  db_.q("INSERT OR IGNORE INTO chunks(sender,corr_id,chunk_id,idx,total,hdr,shell) VALUES(?,?,?,?,?,?,?)",
        {sender, corr, m.get("CHUNK-ID"), std::stoll(m.get("CHUNK")), std::stoll(m.get("CHUNK-TOTAL")), json(m.h).dump(),
         json{{"body", b64_encode(m.body)}}.dump()});
  try_assemble(sender, corr);
  return "stored";
}

void Engine::apply_entries(const std::string& wrapper, const std::string& origin, const std::string& corr,
                           const std::string& dairy_id, int64_t rev, const json& entries) {
  const std::string me = id_.serial_no();
  for (const json& entry : entries) {
    const std::string target = entry.at("target_serial_no");
    db_.q("INSERT OR IGNORE INTO envelopes(origin,corr_id,target,wrapper,entry) VALUES(?,?,?,?,?)", {origin, corr, target, wrapper, entry.dump()});
    if (target != me) continue;
    Bytes dek = proto::unwrap_dek_entry(entry, id_.enc_secret, dairy_id, rev, corr, wrapper);
    db_.q("INSERT OR IGNORE INTO deks(origin,corr_id,dairy_id,rev,dek_enc) VALUES(?,?,?,?,?)",
          {origin, corr, dairy_id, rev, local_seal({{"dek", b64_encode(dek)}})});
  }
  try_assemble(origin, corr);
}

void Engine::store_envelope_code(const std::string& origin, const std::string& corr, const std::string& dairy_id,
                                 int64_t rev, const std::string& message_id,
                                 const std::map<std::string, std::string>& hdr, const json& shell) {
  // The envelope is the authoritative revision record; its metadata opens once a DEK is available.
  if (!shell.contains("meta")) throw Error("BAD_ENVELOPE", "envelope_code requires encrypted metadata");
  const auto base = hdr.find("BASE-REV");
  db_.q("INSERT OR IGNORE INTO revisions(dairy_id,rev,sender,corr_id,message_id,hdr,shell,base_rev,state,received_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
        {dairy_id, rev, origin, corr, message_id, json(hdr).dump(), shell.dump(),
         base == hdr.end() || base->second.empty() ? 0 : std::stoll(base->second), "stored", now_unix()});
  apply_entries(origin, origin, corr, dairy_id, rev, shell.at("entries"));
}

std::string Engine::handle_envelope(const proto::Message& m) {
  const std::string wrapper = m.get("SERIAL-NO");
  const std::string dairy_id = m.get("ID"), corr = m.get("CORR-ID");
  if (dairy_id.empty() || corr.empty() || m.get("REV").empty()) throw Error("BAD_HEADERS", "envelope requires ID, REV and CORR-ID");
  const int64_t rev = std::stoll(m.get("REV"));
  if (m.type() == proto::kEnvelopeCode) {
    store_envelope_code(wrapper, corr, dairy_id, rev, m.message_id, m.h, m.shell);
    return "stored";
  }
  json p = proto::read_plain_payload(m);
  const std::string origin = p.at("origin_serial_no");
  if (p.at("dairy_id") != dairy_id || p.at("rev").get<int64_t>() != rev || p.at("corr_id") != corr)
    throw Error("BAD_HEADERS", "envelope payload differs from headers");
  const auto apply_update = [&](const json& u) -> std::string {
    const std::string o = u.at("origin_serial_no"), uc = u.at("corr_id"), ud = u.at("dairy_id");
    const int64_t ur = u.at("rev").get<int64_t>();
    if (u.contains("envelope")) {
      // A relayed original envelope_code carries its own record: the origin device must be known and
      // trusted, and the stored shell must still verify under that device's key. Items are applied in
      // order; returning early leaves the mail pending for retry_pending, earlier items are idempotent.
      auto od_dev = device(o);
      if (!od_dev) return "pending_sender";
      if (od_dev->trust == "revoked") return "revoked";
      if (od_dev->trust != "trusted") return "pending_trust";
      const json& env = u.at("envelope");
      proto::Message em;
      em.h = env.at("hdr").get<std::map<std::string, std::string>>();
      em.shell = env.at("shell");
      em.message_id = env.value("message_id", "");
      if (em.get("TYPE") != proto::kEnvelopeCode || em.get("SERIAL-NO") != o || em.get("ID") != ud ||
          em.get("CORR-ID") != uc || em.get("REV") != std::to_string(ur))
        throw Error("BAD_ENVELOPE", "relayed envelope does not match its update");
      if (!proto::verify_signature(em, od_dev->dev_pub))
        throw Error("BAD_SIGNATURE", "relayed envelope signature does not verify");
      store_envelope_code(o, uc, ud, ur, em.message_id, em.h, em.shell);
    }
    apply_entries(wrapper, o, uc, ud, ur, u.at("entries"));
    return "stored";
  };
  if (p.contains("updates")) {
    // Batched re-supply: headers mirror the first update; every entry still self-binds its revision inside.
    for (const json& u : p.at("updates")) {
      const std::string s = apply_update(u);
      if (s != "stored") return s;
    }
  } else {
    const std::string s = apply_update(p);
    if (s != "stored") return s;
  }
  return "stored";
}

std::string Engine::handle_late_join(const proto::Message& m) {
  json p = proto::read_plain_payload(m);
  const std::string requester = p.at("requester_serial_no");
  if (requester != m.get("SERIAL-NO")) throw Error("BAD_REQUEST", "requester_serial_no differs from sender");
  for (const json& r : p.at("requests"))
    db_.q("INSERT OR IGNORE INTO late_join(requester,origin,corr_id,dairy_id,rev) VALUES(?,?,?,?,?)",
          {requester, r.at("origin_serial_no"), r.at("corr_id"), r.at("dairy_id"), r.at("rev")});
  if (!uses_wire()) process_late_join();
  return "stored";
}

void Engine::process_late_join() {
  const std::string me = id_.serial_no();
  // Requests are batched per requester into envelope_update mails of at most kEnvelopeUpdateMaxBytes; a batched
  // mail keeps its first update in the legacy top-level fields so older builds still process it.
  for (const json& q : db_.q(
           "SELECT DISTINCT l.requester FROM late_join l JOIN devices d ON d.serial_no=l.requester AND d.trust='trusted' WHERE l.handled=0")) {
    const std::string requester = q["requester"];
    auto req = device(requester);
    json updates = json::array();
    const auto flush = [&]() {
      if (updates.empty()) return;
      json payload = updates.front();
      if (updates.size() > 1) payload["updates"] = updates;
      proto::Message m = new_message(proto::kEnvelopeUpdate, payload.at("dairy_id"), payload.at("rev"), payload.at("corr_id"));
      proto::plain_payload(m, payload);
      enqueue(m, payload.at("dairy_id"), payload.at("corr_id"));
      db_.q("INSERT INTO raw_messages(message_id,type,status,received_at) VALUES(?,?,?,?)", {m.message_id, m.type(), "own", now_unix()});
      updates = json::array();
    };
    for (const json& r : db_.q("SELECT * FROM late_join WHERE requester=? AND handled=0", {requester})) {
      const std::string origin = r["origin"], corr = r["corr_id"], dairy_id = r["dairy_id"];
      const int64_t rev = r["rev"];
      if (!db_.q("SELECT 1 FROM envelopes WHERE origin=? AND corr_id=? AND target=?", {origin, corr, requester}).empty()) {
        db_.q("UPDATE late_join SET handled=1 WHERE requester=? AND origin=? AND corr_id=?", {requester, origin, corr});
        continue;
      }
      auto dek_row = db_.q("SELECT dek_enc FROM deks WHERE origin=? AND corr_id=?", {origin, corr});
      if (dek_row.empty()) continue;
      Bytes dek = b64_decode(local_open(dek_row[0]["dek_enc"])["dek"]);
      json item = {{"dairy_id", dairy_id},
                   {"rev", rev},
                   {"corr_id", corr},
                   {"origin_serial_no", origin},
                   {"entries", json::array({proto::wrap_dek_entry(dek, req->enc_pub, requester, dairy_id, rev, corr, me)})}};
      // When the approver also re-sends the revision itself, its original envelope_code rides in the same
      // batched update — the requester verifies it under the origin's key instead of expecting the mail.
      if (!uses_wire()) {
        auto env_row = db_.q("SELECT message_id, hdr, shell FROM revisions WHERE dairy_id=? AND rev=? AND sender=? AND corr_id=?",
                             {dairy_id, rev, origin, corr});
        if (!env_row.empty())
          item["envelope"] = {{"message_id", env_row[0]["message_id"]},
                              {"hdr", json::parse(env_row[0]["hdr"].get<std::string>())},
                              {"shell", json::parse(env_row[0]["shell"].get<std::string>())}};
      }
      if (!updates.empty() && updates.dump().size() + item.dump().size() > kEnvelopeUpdateMaxBytes) flush();
      updates.push_back(item);
      db_.q("UPDATE late_join SET handled=1 WHERE requester=? AND origin=? AND corr_id=?", {requester, origin, corr});
    }
    flush();
  }
}

// The mailbox is no durable archive (providers and users move or delete mails), so an approved device
// cannot count on finding history there. The approver re-sends every head revision exactly as stored —
// original X-DAIRY-* headers and signed shell under a fresh Message-ID, body mails first — and hands the
// target the DEKs through the late-join path. Relayed envelopes still verify against their origin device.
void Engine::resend_history(const std::string& target) {
  if (target == id_.serial_no()) return;
  if (uses_wire()) {
    for (const auto& row : db_.q("SELECT raw FROM wire_revocations")) {
      auto m = proto::from_rfc822(row["raw"]);
      m.message_id = "<" + random_hex(16) + "@oceandiary>";
      queue_mail(m, "", "");
    }
  }
  // Relayed revisions verify against their origin device, which the target may never have seen
  // (its announce left the mailbox too). Every known device announce goes first, verbatim.
  for (const json& a : db_.q("SELECT raw FROM announces WHERE serial_no NOT IN (?, ?)", {id_.serial_no(), target})) {
    auto relay = proto::from_rfc822(a["raw"], true);
    relay.message_id = "<" + random_hex(16) + "@oceandiary>";
    queue_mail(relay, "", "");
  }
  if (uses_wire()) return;  // Only trust records are pushed; note keys are pulled by X-MSG-ID.
  const auto relay_chunk = [&](const std::string& stored_hdr, const std::string& stored_shell, const std::string& dairy_id,
                               const std::string& corr) {
    auto h = json::parse(stored_hdr).get<std::map<std::string, std::string>>();
    proto::Message m = new_message(proto::kMailChunk, dairy_id, std::stoll(h.at("REV")), corr);
    m.h = std::move(h);
    m.body = b64_decode(json::parse(stored_shell).at("body").get<std::string>());
    queue_mail(m, dairy_id, corr);
    db_.q("INSERT INTO raw_messages(message_id,type,status,received_at) VALUES(?,?,?,?)", {m.message_id, m.type(), "own", now_unix()});
  };
  for (const json& n : db_.q("SELECT DISTINCT dairy_id FROM revisions WHERE state='ready'")) {
    const std::string dairy_id = n["dairy_id"];
    const std::set<std::string> forks = head_shas(dairy_id);
    // Same order as the visible winner in commit_note(): the first row is the winner, forks are the other heads.
    auto rows = db_.q("SELECT rev, sender, corr_id, revision_sha256 FROM revisions WHERE dairy_id=? AND state='ready' "
                      "ORDER BY rev DESC, sender DESC, revision_sha256 DESC",
                      {dairy_id});
    for (size_t i = 0; i < rows.size(); ++i) {
      const json& r = rows[i];
      if (i > 0 && !(r["revision_sha256"].is_string() && forks.count(r["revision_sha256"].get<std::string>()))) continue;
      const std::string origin = r["sender"], corr = r["corr_id"];
      for (const json& c : db_.q("SELECT hdr, shell FROM chunks WHERE sender=? AND corr_id=? ORDER BY idx", {origin, corr}))
        relay_chunk(c["hdr"], c["shell"], dairy_id, corr);
      // The revision's original envelope rides inside the batched envelope_update built by
      // process_late_join() — no separate envelope_code mail is forwarded.
      db_.q("INSERT OR IGNORE INTO late_join(requester,origin,corr_id,dairy_id,rev) VALUES(?,?,?,?,?)", {target, origin, corr, dairy_id, r["rev"]});
    }
  }
  process_late_join();
}

json Engine::request_history() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  const auto requested = uses_wire() ? process_mail_keys(true) : 0;
  return {{"requested", requested + request_missing_deks()}};
}

int64_t Engine::request_missing_deks() {
  json requests = json::array();
  for (const json& r : db_.q("SELECT dairy_id, rev, sender, corr_id FROM revisions WHERE state='stored'")) {
    const std::string origin = r["sender"], corr = r["corr_id"];
    if (!db_.q("SELECT 1 FROM deks WHERE origin=? AND corr_id=?", {origin, corr}).empty()) continue;
    if (db_.q("SELECT 1 FROM envelopes WHERE origin=? AND corr_id=?", {origin, corr}).empty()) continue;
    if (!db_.q("SELECT 1 FROM late_join_sent WHERE origin=? AND corr_id=?", {origin, corr}).empty()) continue;
    requests.push_back({{"dairy_id", r["dairy_id"]}, {"rev", r["rev"]}, {"corr_id", corr}, {"origin_serial_no", origin}});
    db_.q("INSERT INTO late_join_sent(origin,corr_id) VALUES(?,?)", {origin, corr});
  }
  if (!requests.empty()) {
    proto::Message m = new_message(proto::kLateJoinReq);
    proto::plain_payload(m, {{"requester_serial_no", id_.serial_no()}, {"requests", requests}});
    enqueue(m, "", "");
    db_.q("INSERT INTO raw_messages(message_id,type,status,received_at) VALUES(?,?,?,?)", {m.message_id, m.type(), "own", now_unix()});
  }
  return static_cast<int64_t>(requests.size());
}

void Engine::mark_corrupt(const json& row, const std::string& reason) {
  db_.q("UPDATE revisions SET state='corrupt', reason=? WHERE dairy_id=? AND rev=? AND sender=? AND corr_id=?",
        {reason, row["dairy_id"], row["rev"], row["sender"], row["corr_id"]});
}

void Engine::try_assemble(const std::string& origin, const std::string& corr) {
  auto dek_row = db_.q("SELECT dek_enc FROM deks WHERE origin=? AND corr_id=?", {origin, corr});
  if (dek_row.empty()) return;
  Bytes dek = b64_decode(local_open(dek_row[0]["dek_enc"])["dek"]);
  for (const json& row : db_.q("SELECT * FROM revisions WHERE sender=? AND corr_id=? AND state='stored'", {origin, corr})) {
    try {
      assemble_revision(row, dek);
    } catch (const Error& e) {
      mark_corrupt(row, e.code + ": " + e.what());
    } catch (const json::exception& e) {
      mark_corrupt(row, std::string("BAD_PAYLOAD: ") + e.what());
    }
  }
}

namespace {
proto::Message stored_message(const json& hdr, const json& shell) {
  proto::Message m;
  for (auto it = hdr.begin(); it != hdr.end(); ++it) m.h[it.key()] = it.value();
  m.shell = shell;
  return m;
}
}  // namespace

void Engine::assemble_revision(const json& row, const Bytes& dek) {
  const std::string dairy_id = row["dairy_id"], origin = row["sender"], corr = row["corr_id"];
  const int64_t rev = row["rev"];
  proto::Message env = stored_message(json::parse(row["hdr"].get<std::string>()), json::parse(row["shell"].get<std::string>()));
  json p = proto::open_envelope_meta(env, dek);
  if (p.at("dairy_id") != dairy_id || p.at("rev").get<int64_t>() != rev || p.at("sender_serial_no") != origin)
    throw Error("IDENTITY_MISMATCH", "envelope metadata identity differs from headers");
  if (p.at("base_rev").get<int64_t>() != row["base_rev"].get<int64_t>()) throw Error("IDENTITY_MISMATCH", "base_rev differs from header");

  const std::string kind = p.at("payload_kind");
  std::string body;
  if (kind == "content" && p.contains("body")) {
    body = p.at("body").get<std::string>();
    if (sha256_hex(body) != p.at("content_sha256")) throw Error("CONTENT_HASH_MISMATCH", "diary body hash mismatch");
  } else if (kind == "content" && p.contains("parts")) {
    // Current format: the envelope lists every part mail's outer X-MSG-ID (stored as CHUNK-ID).
    const json& parts = p.at("parts");
    auto rows = db_.q("SELECT * FROM chunks WHERE sender=? AND corr_id=?", {origin, corr});
    std::map<std::string, const json*> by_id;
    for (const json& r : rows) by_id[r["chunk_id"].get<std::string>()] = &r;
    if (by_id.size() < parts.size()) return;  // still waiting for part mails
    Bytes assembled;
    int64_t index = 0;
    for (const json& part : parts) {
      auto it = by_id.find(part.at("id").get<std::string>());
      if (it == by_id.end()) return;  // still waiting
      const json& cr = *it->second;
      json hdr = json::parse(cr["hdr"].get<std::string>());
      if (cr["idx"].get<int64_t>() != ++index || cr["total"].get<int64_t>() != (int64_t)parts.size() ||
          hdr.value("ID", "") != dairy_id || hdr.value("REV", "") != std::to_string(rev))
        throw Error("CHUNKS_INCONSISTENT", "part mail does not belong to this envelope");
      proto::Message cm = stored_message(hdr, json::object());
      cm.body = b64_decode(json::parse(cr["shell"].get<std::string>()).at("body"));
      Bytes piece = proto::open_chunk(cm, dek, part.at("zip"), part.at("plain_size").get<size_t>());
      if (sha256_hex(piece) != part.at("sha").get<std::string>()) throw Error("CHUNK_HASH_MISMATCH", "part plaintext hash mismatch");
      assembled.insert(assembled.end(), piece.begin(), piece.end());
    }
    body = to_str(assembled);
    if (sha256_hex(body) != p.at("content_sha256").get<std::string>()) throw Error("CONTENT_HASH_MISMATCH", "reassembled body does not match content_sha256");
  } else if (kind == "content") {  // previously sent multipart diary
    const json& man = p.at("chunks");
    const int64_t total = p.at("chunk_total");
    auto chunk_rows = db_.q("SELECT * FROM chunks WHERE sender=? AND corr_id=? ORDER BY idx", {origin, corr});
    if ((int64_t)chunk_rows.size() < total) return;  // waiting_chunks
    if ((int64_t)chunk_rows.size() != total || (int64_t)man.size() != total) throw Error("CHUNKS_INCONSISTENT", "chunk count differs from manifest");
    std::vector<Bytes> plain((size_t)total);
    for (int64_t i = 0; i < total; ++i) {
      const json& cr = chunk_rows[(size_t)i];
      const json& me = man[(size_t)i];
      json hdr = json::parse(cr["hdr"].get<std::string>());
      if (cr["idx"].get<int64_t>() != i + 1 || me.at("chunk_index").get<int64_t>() != i + 1 || cr["chunk_id"] != me.at("chunk_id") ||
          cr["total"].get<int64_t>() != total || hdr.value("ID", "") != dairy_id || hdr.value("REV", "") != std::to_string(rev))
        throw Error("CHUNKS_INCONSISTENT", "body mail does not belong to this envelope");
      if (hdr.value("CHUNK-SHA256", "") != me.at("cipher_sha256").get<std::string>())
        throw Error("CHUNK_HASH_MISMATCH", "body mail ciphertext hash differs from envelope");
      proto::Message cm = stored_message(hdr, json::object());
      cm.body = b64_decode(json::parse(cr["shell"].get<std::string>()).at("body"));
      Bytes piece = proto::open_chunk(cm, dek, me.at("zip"), me.at("plain_size").get<size_t>());
      if (sha256_hex(piece) != me.at("plain_sha256").get<std::string>()) throw Error("CHUNK_HASH_MISMATCH", "chunk plaintext hash mismatch");
      plain[(size_t)i] = std::move(piece);
    }
    Bytes all;
    for (const json& item : p.at("items")) {
      Bytes data;
      for (const json& idx : item.at("chunk_indexes")) {
        const int64_t k = idx.get<int64_t>();
        if (k < 1 || k > total) throw Error("CHUNKS_INCONSISTENT", "item references an unknown chunk");
        data.insert(data.end(), plain[(size_t)(k - 1)].begin(), plain[(size_t)(k - 1)].end());
      }
      if (sha256_hex(data) != item.at("plain_sha256").get<std::string>()) throw Error("CONTENT_HASH_MISMATCH", "item hash mismatch");
      if (item.at("kind") == "body") body = to_str(data);
      all.insert(all.end(), data.begin(), data.end());
    }
    if (sha256_hex(all) != p.at("content_sha256").get<std::string>()) throw Error("CONTENT_HASH_MISMATCH", "reassembled content does not match content_sha256");
  } else if (kind != "tombstone") {
    throw Error("BAD_KIND", "unknown payload_kind");
  }

  const json& meta = p.at("meta");
  json rec = {{"kind", kind},
              {"title", p.at("title")},
              {"body", body},
              {"content_type", p.at("content_type")},
              {"folder", meta.at("folder")},
              {"tags", meta.at("tags")},
              {"pinned", meta.at("pinned")},
              {"created_at", parse_rfc3339(p.at("created_at"))},
              {"updated_at", parse_rfc3339(p.at("updated_at"))},
              {"deleted_at", kind == "tombstone" ? parse_rfc3339(p.at("deleted_at")) : 0}};
  json canon = {{"kind", kind}, {"title", rec["title"]}, {"body_sha256", sha256_hex(body)}, {"folder", rec["folder"]}, {"tags", rec["tags"]}, {"pinned", rec["pinned"]}};
  const std::string heads = p.contains("resolved_heads") && p["resolved_heads"].is_array() ? p["resolved_heads"].dump() : "[]";
  db_.q("UPDATE revisions SET state='ready', reason=NULL, kind=?, revision_sha256=?, resolved_heads=?, plain_enc=? WHERE dairy_id=? AND rev=? AND sender=? AND corr_id=?",
        {kind, sha256_hex(canon.dump()), heads, local_seal(rec), dairy_id, rev, origin, corr});
  refresh_note(dairy_id);
}

// Ready revisions that are heads beside the visible winner: a revision is a head when it is
// neither an ancestor of the winner (base_rev chain, preferring the same sender at a shared rev)
// nor listed in the resolved_heads of a revision on that chain. Empty result => no conflict.
std::set<std::string> Engine::head_shas(const std::string& dairy_id) {
  auto ready = db_.q("SELECT rev, sender, corr_id, base_rev, revision_sha256, resolved_heads FROM revisions WHERE dairy_id=? AND state='ready' "
                     "ORDER BY rev DESC, sender DESC, revision_sha256 DESC",
                     {dairy_id});
  std::set<std::string> heads;
  if (ready.empty()) return heads;
  std::map<int64_t, std::vector<const json*>> by_rev;
  std::map<std::string, const json*> by_sha;
  for (const json& r : ready) {
    by_rev[r["rev"].get<int64_t>()].push_back(&r);
    if (r["revision_sha256"].is_string()) by_sha[r["revision_sha256"].get<std::string>()] = &r;
  }
  auto key = [](const json& r) { return r["sender"].get<std::string>() + "/" + r["corr_id"].get<std::string>(); };
  // Covered = least ancestor-closure of {winner} ∪ resolved_heads referenced by covered revisions.
  std::set<std::string> covered;
  std::vector<const json*> stack{&ready[0]};
  while (!stack.empty()) {
    const json* cur = stack.back();
    stack.pop_back();
    if (!covered.insert(key(*cur)).second) continue;
    if ((*cur)["resolved_heads"].is_string())
      for (const json& h : json::parse((*cur)["resolved_heads"].get<std::string>())) {
        covered.insert("sha:" + h.get<std::string>());
        auto it = by_sha.find(h.get<std::string>());
        if (it != by_sha.end()) stack.push_back(it->second);
      }
    const int64_t base = (*cur)["base_rev"].get<int64_t>();
    if (base <= 0) continue;
    const json* parent = nullptr;
    for (const json* r : by_rev[base])
      if ((*r)["sender"] == (*cur)["sender"]) { parent = r; break; }
    if (!parent && !by_rev[base].empty()) parent = by_rev[base][0];
    if (parent) stack.push_back(parent);
  }
  std::vector<const json*> uncovered;
  for (const json& r : ready) {
    if (covered.count(key(r))) continue;
    if (r["revision_sha256"].is_string() && covered.count("sha:" + r["revision_sha256"].get<std::string>())) continue;
    uncovered.push_back(&r);
  }
  // Intermediate fork revisions (ancestors of another uncovered revision) are not heads either.
  std::set<std::string> shadowed;
  for (const json* r : uncovered) {
    std::set<std::string> seen;
    const json* cur = r;
    for (size_t s = 0; s <= ready.size(); ++s) {
      const int64_t base = (*cur)["base_rev"].get<int64_t>();
      if (base <= 0) break;
      const json* parent = nullptr;
      for (const json* x : by_rev[base])
        if ((*x)["sender"] == (*cur)["sender"]) { parent = x; break; }
      if (!parent && !by_rev[base].empty()) parent = by_rev[base][0];
      if (!parent || !seen.insert(key(*parent)).second) break;
      shadowed.insert(key(*parent));
      cur = parent;
    }
  }
  for (const json* r : uncovered)
    if (!shadowed.count(key(*r)) && (*r)["revision_sha256"].is_string()) heads.insert((*r)["revision_sha256"].get<std::string>());
  return heads;
}

void Engine::refresh_note(const std::string& dairy_id) {
  auto ready = db_.q("SELECT * FROM revisions WHERE dairy_id=? AND state='ready' ORDER BY rev DESC, sender DESC, revision_sha256 DESC", {dairy_id});
  if (ready.empty()) return;
  const json& winner = ready[0];
  const int64_t top = winner["rev"];
  const bool conflict = !head_shas(dairy_id).empty();
  json rec = local_open(winner["plain_enc"]);
  const bool tombstone = rec["kind"] == "tombstone";

  auto existing = db_.q("SELECT * FROM notes WHERE dairy_id=?", {dairy_id});
  if (existing.empty()) {
    json content = {{"title", rec["title"]}, {"body", rec["body"]}, {"content_type", rec["content_type"]}, {"folder", rec["folder"]}, {"tags", rec["tags"]}};
    db_.q("INSERT INTO notes(dairy_id,content_enc,pinned,deleted,created_at,updated_at,rev,base_rev,dirty,conflict) VALUES(?,?,?,?,?,?,?,?,0,?)",
          {dairy_id, local_seal(content), rec["pinned"].get<bool>() ? 1 : 0, tombstone ? 1 : 0, rec["created_at"], rec["updated_at"], top, top, conflict ? 1 : 0});
set_note_meta_cols(dairy_id, content);
    links_note_written(dairy_id);
    return;
  }
  const json& note = existing[0];
  if (note["dirty"].get<int64_t>() != 0) {
    db_.q("UPDATE notes SET rev=?, conflict=? WHERE dairy_id=?", {top, conflict ? 1 : 0, dairy_id});
    return;
  }
  json content = local_open(note["content_enc"]);
  content["title"] = rec["title"];
  content["content_type"] = rec["content_type"];
  content["folder"] = rec["folder"];
  content["tags"] = rec["tags"];
  if (!tombstone) content["body"] = rec["body"];
  db_.q("UPDATE notes SET content_enc=?, pinned=?, deleted=?, created_at=?, updated_at=?, rev=?, base_rev=?, conflict=? WHERE dairy_id=?",
        {local_seal(content), rec["pinned"].get<bool>() ? 1 : 0, tombstone ? 1 : 0, rec["created_at"], rec["updated_at"], top, top, conflict ? 1 : 0, dairy_id});
  set_note_meta_cols(dairy_id, content);
  links_note_written(dairy_id);
}

// ---------------------------------------------------------------------------------------------------------------------
// Pull / sync / status
// ---------------------------------------------------------------------------------------------------------------------
json Engine::pull() {
  std::lock_guard<std::recursive_mutex> net(net_mu_);
  std::unique_lock<std::recursive_mutex> lk(mu_);
  if (!transport_) throw Error("NO_TRANSPORT", "no mail transport configured");
  const std::shared_ptr<Transport> t = transport_;
  const std::string key = (uses_wire() ? "cursor:wire-keys:" : "cursor:") + t->id();
  std::string cursor = meta_get(key);
  std::set<std::string> self_ids;
  if (uses_wire())
    for (const auto& r : db_.q("SELECT wire_msgid FROM outbox WHERE wire_msgid IS NOT NULL AND "
                               "(type NOT IN ('mail_chunk','envelope_code') OR wire_msgid IN (SELECT msgid FROM mail_keys))"))
      self_ids.insert(r["wire_msgid"].get<std::string>());
  lk.unlock();
  FetchResult fetched = t->fetch_new(cursor, self_ids);
  lk.lock();
  if (transport_ != t) throw Error("TEMPORARY", "mail transport changed during pull");
  std::map<std::string, int> stats;
  std::vector<std::string> processed, failed;
  for (const auto& [ref, msgid] : fetched.self) {
    // Seeing our own X-MSG-ID in the headers confirms delivery; the body never needs to come back.
    db_.q("UPDATE outbox SET state='verified' WHERE wire_msgid=? AND state IN ('accepted','submitting','pending')", {msgid});
    processed.push_back(ref);
    ++stats["self"];
  }
  for (const FetchedMail& mail : fetched.mails) {
    const std::string status = uses_wire() ? receive_wire(mail.raw) : ingest(mail.raw);
    ++stats[status];
    if (status == "corrupt") {
      failed.push_back(mail.ref);  // left unread in the mailbox
      continue;
    }
    processed.push_back(mail.ref);
    if (uses_wire()) continue;
    try {
      db_.q("UPDATE outbox SET state='verified' WHERE message_id=? AND state='accepted'", {proto::from_rfc822(mail.raw).message_id});
    } catch (const std::exception&) {
    }
  }
  lk.unlock();
  if (!processed.empty()) t->mark_processed(processed);
  if (!failed.empty()) t->mark_failed(failed);
  lk.lock();
  if (transport_ != t) throw Error("TEMPORARY", "mail transport changed during pull");
  meta_set(key, cursor);
  // Keep the last folder-scan outcome between scans (the scan runs every 5 minutes, the pull much more
  // often): `at` tells the UI that a new detection happened, so each finding re-alerts.
  if (!fetched.folder_scan.empty() || fetched.junk_count > 0)
    meta_set("junk", json{{"count", fetched.junk_count}, {"dairy_ids", fetched.junk_ids}, {"at", now_unix()}}.dump());
  const auto outer_requested = uses_wire() ? process_mail_keys() : 0;
  process_late_join();
  // A device automatically asks trusted peers for the DEKs of revisions it cannot open (design §9.1);
  // late_join_sent keeps the request idempotent across pulls.
  const int64_t requested = outer_requested + request_missing_deks();
  json out = {{"fetched", (int64_t)fetched.mails.size()},
              {"junk", fetched.junk_count},
              {"requested", requested},
              {"inbox_all", fetched.inbox_all},
              {"inbox_proto", fetched.inbox_proto},
              {"folders", json(fetched.folder_scan)}};
  for (auto& [k, v] : stats) out[k] = v;
  if (stats["corrupt"] > 0) out["corrupt_reason"] = last_corrupt_reason_;
  return out;
}

// Transport failures do not abort a sync: send errors live in the queue, fetch errors are reported in status().
json Engine::sync() {
  std::lock_guard<std::recursive_mutex> net(net_mu_);
  json a = push();
  json b;
  try {
    b = pull();
    std::lock_guard<std::recursive_mutex> lk(mu_);
    db_.q("DELETE FROM meta WHERE k='fetch_error'");
  } catch (const Error& e) {
    if (e.code == "NO_TRANSPORT") throw;
    std::lock_guard<std::recursive_mutex> lk(mu_);
    meta_set("fetch_error", json{{"code", e.code}, {"message", e.what()}, {"at", now_unix()}}.dump());
    b = {{"error", e.code}};
  }
  json c = flush_outbox();
  return {{"push", a}, {"pull", b}, {"flush", c}};
}

json Engine::status() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  auto count = [&](const std::string& sql, const std::vector<json>& args = {}) { return db_.q(sql, args)[0]["c"].get<int64_t>(); };
  return {{"serial_no", id_.serial_no()},
          {"pairing_fp", pairing_fp_},
          {"cert_fp", id_.cert_fp()},
          {"device_name", id_.device_name},
          {"account_id", id_.account_id},
          {"has_transport", transport_ != nullptr},
          {"outbox_unsent", count("SELECT COUNT(*) AS c FROM outbox WHERE state IN ('pending','submitting')")},
          {"outbox_accepted", count("SELECT COUNT(*) AS c FROM outbox WHERE state='accepted'")},
          {"outbox_verified", count("SELECT COUNT(*) AS c FROM outbox WHERE state='verified'")},
          {"send_error", json::parse(meta_get("send_error", "null"))},
          {"send_paused", meta_get("send_paused")},
          {"fetch_error", json::parse(meta_get("fetch_error", "null"))},
          {"junk", json::parse(meta_get("junk", R"({"count":0,"dairy_ids":[]})"))},
          {"pending_messages", count("SELECT COUNT(*) AS c FROM pending")},
          {"corrupt_messages", count("SELECT COUNT(*) AS c FROM raw_messages WHERE status='corrupt'")},
          {"dirty_notes", count("SELECT COUNT(*) AS c FROM notes WHERE dirty=1")},
          {"devices_pending", (uses_wire() ? 0 : count("SELECT COUNT(*) AS c FROM devices WHERE trust='pending'")) +
                              count("SELECT COUNT(*) AS c FROM pairings WHERE hello_seen AND bound_serial IS NULL AND NOT checked AND NOT revoked "
                                    "AND (identity_payload IS NOT NULL OR (fp NOT IN (SELECT fp FROM approvals) AND first_seen > ?))",
                                    {now_unix() - kStalePairingSecs})},
          {"license", license_status()}};
}

// ---------------------------------------------------------------------------------------------------------------------
// Note views and editing
// ---------------------------------------------------------------------------------------------------------------------
std::string Engine::decrypt_state(const std::string& dairy_id) {
  auto rows = db_.q("SELECT state, sender, corr_id, rev FROM revisions WHERE dairy_id=? ORDER BY rev DESC", {dairy_id});
  if (rows.empty()) return "ready";
  const int64_t top = rows[0]["rev"];
  const json* pick = nullptr;
  for (const json& r : rows) {
    if (r["rev"].get<int64_t>() != top) break;
    if (r["state"] == "ready") return "ready";
    if (!pick) pick = &r;
  }
  if ((*pick)["state"] == "corrupt") return "corrupt";
  const std::string origin = (*pick)["sender"], corr = (*pick)["corr_id"];
  if (!db_.q("SELECT 1 FROM deks WHERE origin=? AND corr_id=?", {origin, corr}).empty()) return "waiting_chunks";
  if (db_.q("SELECT 1 FROM envelopes WHERE origin=? AND corr_id=?", {origin, corr}).empty()) return "waiting_envelope";
  return "no_key";
}

std::string Engine::sync_state(const std::string& dairy_id, bool dirty) {
  if (dirty) return "pending";
  auto unsent = db_.q("SELECT COUNT(*) AS c FROM outbox WHERE dairy_id=? AND state IN ('pending','submitting')", {dairy_id})[0]["c"].get<int64_t>();
  if (unsent == 0) return "synced";
  auto sent = db_.q("SELECT COUNT(*) AS c FROM outbox WHERE dairy_id=? AND state IN ('accepted','verified') AND corr_id IN "
                    "(SELECT corr_id FROM outbox WHERE dairy_id=? AND state IN ('pending','submitting'))", {dairy_id, dairy_id})[0]["c"].get<int64_t>();
  return sent > 0 ? "partial" : "pending";
}

json Engine::get_row(const std::string& dairy_id) {
  auto r = db_.q("SELECT * FROM notes WHERE dairy_id=?", {dairy_id});
  if (r.empty()) throw Error("NOTE_NOT_FOUND", "no such note: " + dairy_id);
  return r[0];
}

json Engine::note_json(const json& row, bool with_body) {
  json tags = json::array();
  for (const json& t : db_.q("SELECT tag FROM note_tags WHERE dairy_id=? ORDER BY tag", {row["dairy_id"]})) tags.push_back(t["tag"]);
  const bool dirty = row["dirty"].get<int64_t>() != 0;
  json j = {{"dairy_id", row["dairy_id"]},
            {"title", row["title"]},
            {"summary", ""},
            {"content_type", row["content_type"]},
            {"folder", row["folder"]},
            {"tags", tags},
            {"pinned", row["pinned"].get<int64_t>() != 0},
            {"deleted", row["deleted"].get<int64_t>() != 0},
            {"created_at", row["created_at"]},
            {"updated_at", row["updated_at"]},
            {"rev", row["rev"]},
            {"base_rev", row["base_rev"]},
            {"dirty", dirty},
            {"sync_state", sync_state(row["dairy_id"], dirty)},
            {"decrypt_state", decrypt_state(row["dairy_id"])},
            {"conflict", row["conflict"].get<int64_t>() != 0},
            {"todo_total", row["todo_total"]},
            {"todo_done", row["todo_done"]}};
  if (with_body) {
    const std::string body = local_open(row["content_enc"])["body"];
    j["body"] = body;
    j["summary"] = utf8_prefix(collapse_ws(body), 80);  // derived on open only; never stored
  }
  return j;
}

json Engine::note_create(const json& a) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  const std::string dairy_id = new_dairy_id();
  const int64_t t = now_unix();
  json content = {{"title", a.value("title", "")}, {"body", a.value("body", "")}, {"content_type", a.value("content_type", "markdown")},
                  {"folder", a.value("folder", "")}, {"tags", a.value("tags", json::array())}};
  db_.q("INSERT INTO notes(dairy_id,content_enc,pinned,deleted,created_at,updated_at,rev,base_rev,dirty,conflict) VALUES(?,?,?,0,?,?,0,0,1,0)",
        {dairy_id, local_seal(content), a.value("pinned", false) ? 1 : 0, a.value("created_at", t), t});
  set_note_meta_cols(dairy_id, content);
  links_note_written(dairy_id);
  return note_json(get_row(dairy_id), true);
}

json Engine::note_update(const std::string& dairy_id, const json& patch) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json row = get_row(dairy_id);
  if (row["deleted"].get<int64_t>() != 0) throw Error("NOTE_DELETED", "restore the note before editing");
  json c = local_open(row["content_enc"]);
  bool changed = false;
  for (const char* k : {"title", "body", "content_type", "folder", "tags"})
    if (patch.contains(k) && c[k] != patch[k]) { c[k] = patch[k]; changed = true; }
  const int64_t pinned = patch.contains("pinned") ? (patch["pinned"].get<bool>() ? 1 : 0) : row["pinned"].get<int64_t>();
  changed = changed || pinned != row["pinned"].get<int64_t>();
  if (!changed) return note_json(row, true);  // identical values produce no revision/mail
  db_.q("UPDATE notes SET content_enc=?, pinned=?, updated_at=?, dirty=1 WHERE dairy_id=?", {local_seal(c), pinned, now_unix(), dairy_id});
  set_note_meta_cols(dairy_id, c);
  links_note_written(dairy_id);
  return note_json(get_row(dairy_id), true);
}

json Engine::note_delete(const std::string& dairy_id) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json row = get_row(dairy_id);
  if (row["rev"].get<int64_t>() == 0 && db_.q("SELECT 1 FROM revisions WHERE dairy_id=?", {dairy_id}).empty()) {
    db_.q("DELETE FROM notes WHERE dairy_id=?", {dairy_id});
    db_.q("DELETE FROM note_tags WHERE dairy_id=?", {dairy_id});
    links_note_written(dairy_id);
    return {{"dairy_id", dairy_id}, {"discarded", true}};
  }
  db_.q("UPDATE notes SET deleted=1, updated_at=?, dirty=1 WHERE dairy_id=?", {now_unix(), dairy_id});
  links_note_written(dairy_id);
  return note_json(get_row(dairy_id), false);
}

json Engine::note_restore(const std::string& dairy_id) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json row = get_row(dairy_id);
  if (row["deleted"].get<int64_t>() == 0) throw Error("NOTE_NOT_DELETED", "note is not deleted");
  json c = local_open(row["content_enc"]);
  auto last = db_.q("SELECT plain_enc FROM revisions WHERE dairy_id=? AND state='ready' AND kind='content' ORDER BY rev DESC LIMIT 1", {dairy_id});
  if (!last.empty()) c["body"] = local_open(last[0]["plain_enc"])["body"];
  db_.q("UPDATE notes SET content_enc=?, deleted=0, updated_at=?, dirty=1 WHERE dairy_id=?", {local_seal(c), now_unix(), dairy_id});
  set_note_meta_cols(dairy_id, c);
  links_note_written(dairy_id);
  return note_json(get_row(dairy_id), true);
}

json Engine::placeholder_json(const std::string& dairy_id) {
  return {{"dairy_id", dairy_id}, {"title", ""}, {"summary", ""}, {"body", ""}, {"placeholder", true}, {"pinned", false}, {"deleted", false},
          {"updated_at", 0}, {"decrypt_state", decrypt_state(dairy_id)}, {"sync_state", "synced"}, {"conflict", false}, {"todo_total", 0},
          {"todo_done", 0}, {"folder", ""}, {"tags", json::array()}, {"dirty", false}};
}

json Engine::note_purge(const std::string& dairy_id) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json row = get_row(dairy_id);
  if (row["deleted"].get<int64_t>() == 0) throw Error("NOTE_NOT_DELETED", "only notes in the trash can be purged");
  Tx tx(db_);
  const std::string rev_keys = "(SELECT sender, corr_id FROM revisions WHERE dairy_id=?)";
  db_.q("DELETE FROM chunks WHERE (sender, corr_id) IN " + rev_keys, {dairy_id});
  db_.q("DELETE FROM envelopes WHERE (origin, corr_id) IN " + rev_keys, {dairy_id});
  db_.q("DELETE FROM deks WHERE (origin, corr_id) IN " + rev_keys, {dairy_id});
  db_.q("DELETE FROM late_join WHERE dairy_id=?", {dairy_id});
  db_.q("DELETE FROM mail_keys WHERE dairy_id=?", {dairy_id});
  db_.q("DELETE FROM revisions WHERE dairy_id=?", {dairy_id});
  db_.q("DELETE FROM notes WHERE dairy_id=?", {dairy_id});
  db_.q("DELETE FROM note_tags WHERE dairy_id=?", {dairy_id});
  links_note_written(dairy_id);
  tx.commit();
  return {{"dairy_id", dairy_id}, {"purged", true}};
}

json Engine::note_get(const std::string& dairy_id) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  if (db_.q("SELECT 1 FROM notes WHERE dairy_id=?", {dairy_id}).empty() && !db_.q("SELECT 1 FROM revisions WHERE dairy_id=?", {dairy_id}).empty())
    return placeholder_json(dairy_id);
  return note_json(get_row(dairy_id), true);
}

json Engine::note_list(const json& opts) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  const bool trash = opts.value("trash", false);
  const std::string query = lower_ascii(opts.value("query", ""));
  const std::string folder = opts.value("folder", "");
  const std::string tag = opts.value("tag", "");
  const int64_t created_after = opts.value("created_after", (int64_t)0);
  const int64_t created_before = opts.value("created_before", (int64_t)0);
  const bool dated = created_after != 0 || created_before != 0;
  std::vector<json> items;
  std::string where = "deleted=?";
  std::vector<json> params{trash ? 1 : 0};
  if (!folder.empty()) { where += " AND (folder=? OR instr(folder,?)=1)"; params.push_back(folder); params.push_back(folder + "/"); }
  if (!tag.empty()) { where += " AND dairy_id IN (SELECT dairy_id FROM note_tags WHERE tag=?)"; params.push_back(tag); }
  if (created_after) { where += " AND created_at>=?"; params.push_back(created_after); }
  if (created_before) { where += " AND created_at<?"; params.push_back(created_before); }
  for (const json& row : db_.q("SELECT * FROM notes WHERE " + where, params)) {
    if (!query.empty() && lower_ascii(row["title"].get<std::string>() + "\n" + local_open(row["content_enc"])["body"].get<std::string>()).find(query) == std::string::npos) continue;
    items.push_back(note_json(row, false));
  }
  if (!trash && query.empty() && folder.empty() && tag.empty() && !dated) {
    for (const json& r : db_.q("SELECT DISTINCT dairy_id FROM revisions WHERE dairy_id NOT IN (SELECT dairy_id FROM notes)")) {
      json j = placeholder_json(r["dairy_id"]);
      j.erase("body");
      items.push_back(std::move(j));
    }
  }
  std::stable_sort(items.begin(), items.end(), [](const json& a, const json& b) {
    if (a["pinned"] != b["pinned"]) return a["pinned"].get<bool>();
    return a["updated_at"].get<int64_t>() > b["updated_at"].get<int64_t>();
  });
  return items;
}

json Engine::note_versions(const std::string& dairy_id) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  const std::set<std::string> heads = head_shas(dairy_id);
  json out = json::array();
  bool first = true;
  for (const json& r : db_.q("SELECT rev, sender, base_rev, revision_sha256, plain_enc FROM revisions WHERE dairy_id=? AND state='ready' ORDER BY rev DESC, sender DESC, revision_sha256 DESC", {dairy_id})) {
    json rec = local_open(r["plain_enc"]);
    const bool head = first || (r["revision_sha256"].is_string() && heads.count(r["revision_sha256"].get<std::string>()));
    out.push_back({{"rev", r["rev"]}, {"sender_serial_no", r["sender"]}, {"base_rev", r["base_rev"]}, {"kind", rec["kind"]}, {"title", rec["title"]},
                   {"body", rec["body"]}, {"updated_at", rec["updated_at"]}, {"is_visible", first}, {"is_head", head}});
    first = false;
  }
  return out;
}

json Engine::note_resolve(const std::string& dairy_id, const json& merged) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json row = get_row(dairy_id);
  json c = local_open(row["content_enc"]);
  for (const char* k : {"title", "body", "content_type", "folder", "tags"})
    if (merged.contains(k)) c[k] = merged[k];
  db_.q("UPDATE notes SET content_enc=?, updated_at=?, base_rev=rev, dirty=1 WHERE dairy_id=?", {local_seal(c), now_unix(), dairy_id});
  set_note_meta_cols(dairy_id, c);
  links_note_written(dairy_id);
  return note_json(get_row(dairy_id), true);
}

// ---- [[wikilinks]] (Obsidian-style note relations) ----------------------------------------------------------------
namespace {
const std::regex kLinkRe(R"(\[\[([^\[\]|]+)(?:\|([^\[\]]+))?\]\])");
std::string trim(const std::string& s) {
  const size_t a = s.find_first_not_of(" \t"), b = s.find_last_not_of(" \t");
  return a == std::string::npos ? "" : s.substr(a, b - a + 1);
}
}  // namespace

std::vector<json> Engine::extract_links(const std::string& body) {
  std::vector<json> out;
  for (std::sregex_iterator it(body.begin(), body.end(), kLinkRe), end; it != end; ++it) {
    std::string target = trim((*it)[1].str());
    const size_t hash = target.find('#');
    if (hash != std::string::npos) target = trim(target.substr(0, hash));
    if (target.empty()) continue;
    std::string alias = it->size() > 2 ? trim((*it)[2].str()) : "";
    out.push_back({{"target", target}, {"alias", alias}});
  }
  return out;
}

// Notes link only by dairy_id; titles are never used for link resolution.
std::string Engine::resolve_link(const std::string& target) {
  if (!db_.q("SELECT 1 FROM notes WHERE dairy_id=?", {target}).empty()) return target;
  if (!db_.q("SELECT 1 FROM revisions WHERE dairy_id=? LIMIT 1", {target}).empty()) return target;
  return "";
}

json Engine::note_links(const std::string& dairy_id) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json row = get_row(dairy_id);
  const std::string body = local_open(row["content_enc"])["body"];
  json out = json::array();
  for (const json& l : extract_links(body)) {
    const std::string id = resolve_link(l["target"]);
    json j = {{"target", l["target"]}, {"alias", l["alias"]}, {"found", !id.empty()}};
    if (!id.empty() && id != dairy_id) {
      j["dairy_id"] = id;
      auto rows = db_.q("SELECT 1 FROM notes WHERE dairy_id=?", {id});
      j["title"] = rows.empty() ? "" : note_json(get_row(id), false)["title"].get<std::string>();
    }
    out.push_back(std::move(j));
  }
  return out;
}

json Engine::note_backlinks(const std::string& dairy_id) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json out = json::array();
  std::map<std::string, std::string> src_alias;
  for (const json& row : db_.q("SELECT src, alias FROM note_links WHERE dst=? AND src!=?", {dairy_id, dairy_id}))
    src_alias.emplace(row["src"].get<std::string>(), row["alias"].get<std::string>());
  for (const auto& [src_id, alias] : src_alias) {
    const json src = get_row(src_id);
    if (src.empty() || src["deleted"].get<int64_t>() != 0) continue;
    out.push_back({{"dairy_id", src_id}, {"title", src["title"]}, {"alias", alias}});
  }
  return out;
}

// Derived link index (note_links table): rebuilt per note on every content/meta write; dst re-resolved
// globally so links to deleted/restored/renamed IDs stay correct.
void Engine::rebuild_note_links(const std::string& dairy_id) {
  db_.q("DELETE FROM note_links WHERE src=?", {dairy_id});
  auto rows = db_.q("SELECT deleted, content_enc FROM notes WHERE dairy_id=?", {dairy_id});
  if (rows.empty() || rows[0]["deleted"].get<int64_t>() != 0) return;
  const json c = local_open(rows[0]["content_enc"]);
  std::map<std::pair<std::string, std::string>, int> counts;
  for (const json& l : extract_links(c["body"].get<std::string>()))
    ++counts[{l["target"].get<std::string>(), l["alias"].get<std::string>()}];
  for (const auto& [key, cnt] : counts) {
    const std::string dst = resolve_link(key.first);
    db_.q("INSERT INTO note_links(src,raw,alias,dst,cnt) VALUES(?,?,?,?,?)", {dairy_id, key.first, key.second, dst, cnt});
  }
}

void Engine::reresolve_link_dsts() {
  for (const json& row : db_.q("SELECT rowid AS rid, raw, dst FROM note_links")) {
    const std::string dst = resolve_link(row["raw"]);
    if (dst != row["dst"].get<std::string>())
      db_.q("UPDATE note_links SET dst=? WHERE rowid=?", {dst, row["rid"]});
  }
}

void Engine::links_note_written(const std::string& dairy_id) {
  rebuild_note_links(dairy_id);
  reresolve_link_dsts();
}

void Engine::rebuild_all_note_links() {
  db_.q("DELETE FROM note_links");
  for (const json& row : db_.q("SELECT dairy_id FROM notes WHERE deleted=0")) rebuild_note_links(row["dairy_id"]);
}

json Engine::note_graph() {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  json nodes = json::array();
  for (const json& row : db_.q("SELECT dairy_id, pinned, title, folder FROM notes WHERE deleted=0 ORDER BY updated_at DESC"))
    nodes.push_back({{"dairy_id", row["dairy_id"]}, {"title", row["title"]}, {"folder", row["folder"]}, {"pinned", row["pinned"].get<int64_t>() != 0}});
  json out_edges = json::array();
  for (const json& e : db_.q(
           "SELECT l.src, l.dst, SUM(l.cnt) AS cnt FROM note_links l "
           "JOIN notes s ON s.dairy_id=l.src AND s.deleted=0 "
           "JOIN notes t ON t.dairy_id=l.dst AND t.deleted=0 "
           "WHERE l.src!=l.dst GROUP BY l.src, l.dst ORDER BY l.src, l.dst")) {
    out_edges.push_back({{"from", e["src"]}, {"to", e["dst"]}, {"count", e["cnt"]}});
  }
  return {{"nodes", nodes}, {"edges", out_edges}};
}

}  // namespace od
