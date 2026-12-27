#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <future>
#include <iostream>
#include <set>
#include <thread>

#include "od_cert.hpp"
#include "od_crypto.hpp"
#include "od_engine.hpp"
#include "od_mail.hpp"
#include "od_mail_curl.hpp"
#include "od_mail_tokens.hpp"
#include "od_oauth.hpp"
#include "od_protocol.hpp"
#include "od_wire.hpp"
#include "ocean_core.h"

using namespace od;
namespace fs = std::filesystem;

static int g_failed = 0, g_checks = 0;
#define CHECK(cond)                                                                \
  do {                                                                             \
    ++g_checks;                                                                    \
    if (!(cond)) {                                                                 \
      ++g_failed;                                                                  \
      std::printf("    FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);              \
    }                                                                              \
  } while (0)
#define CHECK_EQ(a, b) CHECK((a) == (b))
#define CHECK_THROWS_CODE(expr, ecode)                                             \
  do {                                                                             \
    ++g_checks;                                                                    \
    try {                                                                          \
      expr;                                                                        \
      ++g_failed;                                                                  \
      std::printf("    FAIL %s:%d: expected Error %s\n", __FILE__, __LINE__, ecode); \
    } catch (const Error& e) {                                                     \
      if (e.code != (ecode)) {                                                     \
        ++g_failed;                                                                \
        std::printf("    FAIL %s:%d: got %s expected %s\n", __FILE__, __LINE__, e.code.c_str(), ecode); \
      }                                                                            \
    }                                                                              \
  } while (0)

static std::vector<std::pair<std::string, std::function<void()>>>& tests() {
  static std::vector<std::pair<std::string, std::function<void()>>> t;
  return t;
}
struct Reg {
  Reg(const char* n, std::function<void()> f) { tests().emplace_back(n, std::move(f)); }
};
#define TEST(name)                      \
  static void name();                   \
  static Reg reg_##name(#name, name);   \
  static void name()

// ---- helpers -----------------------------------------------------------------------------------------------------
struct TempDir {
  fs::path p;
  TempDir() {
    p = fs::temp_directory_path() / ("od_test_" + random_hex(6));
    fs::create_directories(p);
  }
  ~TempDir() { fs::remove_all(p); }
  std::string db(const std::string& name) const { return (p / (name + ".db")).string(); }
};

struct Device {
  std::string mailbox;
  std::unique_ptr<Engine> e;
  Device(const TempDir& d, const std::string& name, const std::string& mailbox_name) : mailbox(mailbox_name) {
    e = std::make_unique<Engine>(d.db(name), Identity::generate("acct_test", name));
    e->set_transport(std::make_shared<MemoryMailbox>(mailbox_name));
  }
  json sync() { return e->sync(); }
};

static void trust_each_other(Device& a, Device& b) {
  a.sync();
  b.sync();
  a.sync();
  b.sync();
  a.e->device_approve(b.e->identity().serial_no());
  b.e->device_approve(a.e->identity().serial_no());
  a.sync();
  b.sync();
  a.sync();
  b.sync();
}

static std::string trust_of(Engine& e, const std::string& serial) {
  for (const json& d : e.devices())
    if (d["serial_no"] == serial) return d["trust"];
  return "absent";
}

// ---- crypto -----------------------------------------------------------------------------------------------------
TEST(hchacha20_matches_rfc_vector) {
  Bytes key(32);
  for (int i = 0; i < 32; ++i) key[i] = (uint8_t)i;
  Bytes nonce = {0, 0, 0, 9, 0, 0, 0, 0x4a, 0, 0, 0, 0, 0x31, 0x41, 0x59, 0x27};
  CHECK_EQ(hex_encode(crypto::hchacha20(key, nonce)), "82413b4227b27bfed30e42508a877d73a0f9e4d58a74a853c12ec41326d3ecdc");
}

TEST(xchacha_roundtrip_and_tamper) {
  Bytes key = random_bytes(32), nonce = random_bytes(24), aad = to_bytes("aad");
  Bytes ct = crypto::xchacha_seal(key, nonce, aad, to_bytes("hello"));
  CHECK_EQ(to_str(crypto::xchacha_open(key, nonce, aad, ct)), "hello");
  CHECK_THROWS_CODE(crypto::xchacha_open(key, nonce, to_bytes("other"), ct), "AEAD_AUTH_FAILED");
  ct[0] ^= 1;
  CHECK_THROWS_CODE(crypto::xchacha_open(key, nonce, aad, ct), "AEAD_AUTH_FAILED");
}

TEST(ed25519_and_hpke) {
  auto kp = crypto::ed25519_generate();
  Bytes sig = crypto::ed25519_sign(kp.secret, to_bytes("m"));
  CHECK(crypto::ed25519_verify(kp.pub, to_bytes("m"), sig));
  CHECK(!crypto::ed25519_verify(kp.pub, to_bytes("n"), sig));
  auto x = crypto::x25519_generate();
  Bytes secret = random_bytes(32);
  auto s = crypto::hpke_seal(x.pub, to_bytes("info"), to_bytes("aad"), secret);
  CHECK(crypto::hpke_open(x.secret, s.enc, to_bytes("info"), to_bytes("aad"), s.ct) == secret);
  CHECK_THROWS_CODE(crypto::hpke_open(x.secret, s.enc, to_bytes("other"), to_bytes("aad"), s.ct), "HPKE_AUTH_FAILED");
}

// ---- certificates ------------------------------------------------------------------------------------------------
TEST(wire_hello_public_vector_and_key_binding) {
  Identity id;
  id.device_name = "private-name";
  id.dev_secret = b64_decode("nWGxne/9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A=");
  id.enc_pub = b64_decode("hSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo=");
  auto p = wire::make_hello(id);
  auto mail = wire::write_mail(p, "a@example.org", "a@example.org");
  auto keys = wire::verify_hello(wire::read_mail(mail));
  CHECK_EQ(keys.encryption, id.enc_pub);
  CHECK_EQ(keys.fingerprint, "b5ab7bd36d8da4e91934d2d1338fa5b7092337c5a3c7dc795dd77dd7df254aae");
  CHECK_EQ(hex_encode(Bytes(p.body.begin() + 65, p.body.end())),
           "5c67b61b393b7a357fdefe23b8ffd27b1d29b926b7ee2f1d0c88a6ded38f83ff"
           "5369238b630f71eaaaa1f940aa68289d92b5e9bd85bc0bc504b5ad7206dfc608");
  CHECK_THROWS_CODE(wire::read_mail("X-DAIRY-MSG: sealed\r\n" + mail), "BAD_WIRE");
  CHECK_THROWS_CODE(wire::read_mail("X-DAIRY-ID: leaked\r\n" + mail), "BAD_WIRE");
  p.body[33] ^= 1;
  CHECK_THROWS_CODE(wire::verify_hello(p), "BAD_WIRE");
}

TEST(wire_one_ciphertext_four_recipients_and_excluded_peer) {
  std::vector<crypto::KeyPair> peers;
  std::vector<Bytes> recipients;
  for (int i = 0; i < 4; ++i) {
    peers.push_back(crypto::x25519_generate());
    recipients.push_back(peers.back().pub);
  }
  auto payload = to_bytes("private revision and device identity");
  auto mail = wire::write_mail(wire::seal(payload, recipients), "a@example.org", "a@example.org");
  auto packet = wire::read_mail(mail);
  CHECK_EQ(packet.body.size(), 26 + 4 * 80 + payload.size() + 16);
  CHECK(mail.find("X-DAIRY-MSG: sealed\r\n") != std::string::npos);
  CHECK(mail.find("X-MSG-ID: ") != std::string::npos);
  CHECK(mail.find("Content-Type: text/plain") != std::string::npos);
  CHECK(to_str(packet.body).find(to_str(payload)) == std::string::npos);
  for (auto& peer : peers) CHECK_EQ(wire::open(packet, peer.secret), std::optional<Bytes>(payload));
  CHECK(!wire::open(packet, crypto::x25519_generate().secret));
  packet.body.back() ^= 1;
  CHECK_THROWS_CODE(wire::open(packet, peers.front().secret), "AEAD_AUTH_FAILED");
  packet.body.back() ^= 1;
  packet.body[26 + 79] ^= 1;  // another recipient's slot is part of the payload AAD
  CHECK_THROWS_CODE(wire::open(packet, peers.back().secret), "AEAD_AUTH_FAILED");
  recipients.pop_back();
  CHECK(!wire::open(wire::seal(payload, recipients), peers.back().secret));
  CHECK_THROWS_CODE(wire::seal(Bytes(4 * 1024 * 1024), recipients), "MAIL_TOO_LARGE");
}

TEST(pairing_requires_checked_hello_and_matching_identity_in_either_order) {
  TempDir dir;
  Identity a = Identity::generate("a", "Private A"), b = Identity::generate("b", "Private B");
  Engine first(dir.db("a"), a);
  auto second = std::make_unique<Engine>(dir.db("b"), b);
  auto hello_a = wire::make_hello(a), hello_b = wire::make_hello(b);
  std::string id_a = "pair:" + first.status()["pairing_fp"].get<std::string>();
  std::string id_b = "pair:" + second->status()["pairing_fp"].get<std::string>();
  CHECK_EQ(first.ingest_pairing(hello_a), "self");
  CHECK_EQ(first.ingest_pairing(hello_b), "discovered");
  CHECK_EQ(first.ingest_pairing(hello_b), "duplicate");
  CHECK_EQ(first.status()["devices_pending"], 1);
  CHECK(first.devices().dump().find("Private B") == std::string::npos);
  first.device_approve(id_b);
  CHECK_EQ(first.devices().back()["trust"], "awaiting_identity");
  CHECK_EQ(trust_of(first, b.serial_no()), "absent");

  // Read the actual queued public approval without accessing a network or a real mailbox.
  auto queued = [&](const std::string& name) {
    Db db(dir.db(name));
    auto rows = db.q("SELECT raw FROM outbox WHERE type='pair_identity'");
    CHECK_EQ(rows.size(), 1u);
    return wire::read_mail(rows.at(0)["raw"]);
  };
  auto proof_a = queued("a");
  CHECK_EQ(first.ingest_pairing(proof_a), "approved");
  CHECK_EQ(second->ingest_pairing(proof_a), "awaiting_confirmation");
  CHECK_EQ(second->devices().size(), 1u);
  second.reset();  // a proof arriving before hello survives a restart
  second = std::make_unique<Engine>(dir.db("b"), b);
  CHECK_EQ(second->ingest_pairing(hello_a), "discovered");
  second->device_approve(id_a);
  CHECK_EQ(trust_of(*second, a.serial_no()), "trusted");
  auto proof_b = queued("b");
  auto altered = wire::unpack_message(proof_b.body);
  altered.shell["sig"] = b64_encode(Bytes(64));
  CHECK_THROWS_CODE(first.ingest_pairing({wire::Kind::approve, wire::pack_message(altered)}), "BAD_PAIRING");
  CHECK_EQ(trust_of(first, b.serial_no()), "absent");
  CHECK_EQ(first.ingest_pairing(proof_b), "bound");
  CHECK_EQ(trust_of(first, b.serial_no()), "trusted");
  CHECK_EQ(first.ingest_pairing(proof_b), "duplicate");
  first.device_revoke(id_b);
  CHECK_EQ(first.ingest_pairing(proof_b), "revoked");
  CHECK_EQ(first.ingest_pairing(hello_b), "revoked");
  CHECK_THROWS_CODE(first.device_approve(id_b), "DEVICE_REVOKED");
  CHECK_EQ(trust_of(first, b.serial_no()), "revoked");

  // A late joiner ignores requests that already carry a public approval, in either arrival order.
  Identity c = Identity::generate("c", "Private C");
  Engine late(dir.db("c"), c);
  CHECK_EQ(late.ingest_pairing(proof_a), "approved");
  CHECK_EQ(late.ingest_pairing(hello_b), "approved");
  CHECK_EQ(late.ingest_pairing(hello_a), "discovered");
  CHECK_EQ(late.status()["devices_pending"], 1);
  CHECK_EQ(late.ingest_pairing(proof_b), "approved");
  CHECK_EQ(late.status()["devices_pending"], 0);
}

TEST(wire_mailbox_cutover_pairs_four_devices_and_migrates_pending_notes) {
  struct Mailbox : MemoryMailbox {
    Mailbox() : MemoryMailbox("wire-rollout") {}
    std::string wire_address() const override { return "sync@example.test"; }
    SendResult send_batch(const std::vector<std::string>& mails) override {
      for (const auto& raw : mails) {
        wire::read_mail(raw);
        CHECK(raw.find("Subject: Sync\r\n") != std::string::npos);
        CHECK(raw.find("X-DAIRY-ID:") == std::string::npos);
      }
      return MemoryMailbox::send_batch(mails);
    }
  };
  auto box = std::make_shared<Mailbox>();
  TempDir dir;
  Engine a(dir.db("a"), Identity::generate("a", "Alice"));
  auto old = a.note_create({{"title", "queued before upgrade"}, {"body", "offline edit"}});
  a.commit();  // an existing logical outbox and no transport at all
  {
    Db db(dir.db("a"));
    auto row = db.q("SELECT id,raw FROM outbox WHERE type='envelope_code'").at(0);
    std::string raw = row["raw"];
    auto m = proto::from_rfc822(raw);
    raw.resize(raw.find("X-DAIRY-V:"));
    raw.replace(raw.find("application/octet-stream"), std::string("application/octet-stream").size(),
                "application/vnd.oceandiary+json; charset=utf-8");
    raw += "\r\n" + b64_encode(to_bytes(m.shell.dump())) + "\r\n";
    db.q("UPDATE outbox SET raw=? WHERE id=?", {raw, row["id"]});
  }
  Engine b(dir.db("b"), Identity::generate("b", "Bob")), c(dir.db("c"), Identity::generate("c", "C"));
  Engine d(dir.db("d"), Identity::generate("d", "D"));
  std::vector<Engine*> online{&a, &b};
  a.set_transport(box);
  b.set_transport(box);
  auto rounds = [&](int n) {
    while (n-- > 0)
      for (auto* e : online) {
        e->sync();
        CHECK(e->status()["fetch_error"].is_null() && e->status()["send_error"].is_null());
        CHECK_EQ(e->status()["corrupt_messages"], 0);
      }
  };
  auto approve = [](Engine& x, Engine& y) { x.device_approve("pair:" + y.status()["pairing_fp"].get<std::string>()); };
  rounds(2);
  CHECK(b.note_list(json::object()).empty());
  CHECK_EQ(Db(dir.db("b")).q("SELECT count(*) n FROM outbox WHERE type='key_req'")[0]["n"], 0);
  approve(a, b);
  approve(b, a);
  rounds(4);
  CHECK_EQ(b.note_get(old["dairy_id"])["body"], "offline edit");
  CHECK_EQ(Db(dir.db("a")).q("SELECT count(*) n FROM outbox WHERE type='mail_chunk'")[0]["n"], 0);
  CHECK_EQ(Db(dir.db("a")).q("SELECT count(*) n FROM outbox WHERE type='key_bundle'")[0]["n"], 1);
  CHECK(a.status()["outbox_verified"].get<int>() > 0);
  for (auto* late : {&c, &d}) {
    // Recovery needs the original encrypted mail, not a fresh copy sent by an approver.
    late->set_transport(box);
    online.push_back(late);
    rounds(2);
    approve(a, *late);
    approve(*late, a);
    rounds(6);
    CHECK_EQ(late->note_get(old["dairy_id"])["body"], "offline edit");
  }
  for (auto* x : online)
    for (auto* y : online) CHECK_EQ(trust_of(*x, y->identity().serial_no()), "trusted");
  // B fetches D's request and A's answer in the same pull. B knows the key but must not send it again.
  const auto existing = Db(dir.db("a")).q("SELECT wire_msgid FROM outbox WHERE type='envelope_code'")[0]["wire_msgid"];
  const auto nonce = random_hex(16);
  auto req = proto::make_message("d@test", "d@test", "key_req", d.identity().serial_no(), "", 0, "");
  proto::plain_payload(req, {{"request", nonce}, {"target", d.identity().serial_no()}, {"ids", json::array({existing})}});
  proto::sign(req, d.identity().dev_secret);
  box->send(wire::write_mail(wire::seal(wire::pack_message(req), {a.identity().enc_pub, b.identity().enc_pub}), "d@test", "d@test"));
  auto replies = [&] { return Db(dir.db("b")).q("SELECT count(*) n FROM outbox WHERE type='key_bundle'")[0]["n"]; };
  const auto before = replies();
  a.pull();
  a.push();
  b.pull();
  CHECK_EQ(replies(), before);
  CHECK_EQ(Db(dir.db("b")).q("SELECT answered FROM key_requests WHERE request=?", {nonce}).at(0)["answered"], 1);
  auto bundled = proto::read_plain_payload(proto::from_rfc822(Db(dir.db("a")).q(
      "SELECT raw FROM outbox WHERE type='key_bundle' ORDER BY id DESC LIMIT 1")[0]["raw"]));
  CHECK_EQ(bundled["request"], nonce);
  wire::Packet private_keys{wire::Kind::sealed, b64_decode(bundled["keys"])};
  CHECK(!wire::open(private_keys, b.identity().enc_secret));
  CHECK(wire::open(private_keys, d.identity().enc_secret).has_value());
  d.note_update(old["dairy_id"], {{"body", "four recipients"}});
  rounds(2);
  for (auto* x : online) CHECK_EQ(x->note_get(old["dairy_id"])["body"], "four recipients");
  auto queued = b.note_create({{"title", "private after revocation"}, {"body", "not for D"}});
  b.commit();  // logical revision committed before B learns of revocation, but not sent
  a.device_revoke(d.identity().serial_no());
  a.push();
  b.pull();
  c.pull();
  CHECK_EQ(trust_of(b, d.identity().serial_no()), "revoked");
  CHECK_EQ(trust_of(c, d.identity().serial_no()), "revoked");
  rounds(3);
  CHECK_EQ(c.note_get(queued["dairy_id"])["body"], "not for D");
  for (const auto& note : d.note_list(json::object())) CHECK(note["dairy_id"] != queued["dairy_id"]);
}

TEST(self_sealed_mail_is_not_locked_when_body_is_fetched) {
  TempDir dir;
  Engine e(dir.db("e"), Identity::generate("a", "dev"));
  const Identity peer = Identity::generate("b", "peer");
  auto packet = wire::seal(to_bytes("targeted proof"), {peer.enc_pub});
  std::string id;
  const std::string raw = wire::write_mail(packet, "a@example.test", "a@example.test", &id);
  const std::string receipt = sha256_hex(id + ":sealed:" + sha256_hex(packet.body));
  Db db(dir.db("e"));
  db.q("INSERT INTO outbox(message_id,dairy_id,corr_id,raw,created_at,sent,type,size,state,wire_receipt,wire_msgid) "
        "VALUES(?,?,?,?,?,1,'pair_identity',?,'accepted',?,?)",
        {"<" + id + "@oceandiary>", "", "pair:test", raw, now_unix(), (int64_t)raw.size(), receipt, id});

  struct OneShot : Transport {
    explicit OneShot(std::string r) : raw(std::move(r)) {}
    std::string raw;
    std::string id() const override { return "test:oneshot"; }
    std::string wire_address() const override { return "sync@example.test"; }
    SendResult send_batch(const std::vector<std::string>&) override { return {0, "", ""}; }
    FetchResult fetch_new(std::string& cursor, const std::set<std::string>&) override {
      FetchResult out;
      if (cursor.empty() && !raw.empty()) {
        out.mails.push_back({"0", raw});
        cursor = "1";
      }
      return out;
    }
  };
  e.set_transport(std::make_shared<OneShot>(raw));
  const json pulled = e.pull();
  CHECK_EQ(pulled["self"], 1);
  CHECK(!pulled.contains("not_recipient"));
  CHECK_EQ(Db(dir.db("e")).q("SELECT COUNT(*) n FROM locked_mail")[0]["n"], 0);
  CHECK_EQ(Db(dir.db("e")).q("SELECT state FROM outbox WHERE wire_msgid=?", {id})[0]["state"], "verified");
}

TEST(key_requests_split_after_9000_ids) {
  TempDir dir;
  Device a(dir, "a", "key-count"), b(dir, "b", "key-count");
  trust_each_other(a, b);
  struct WireBox : MemoryMailbox {
    WireBox() : MemoryMailbox("key-count") {}
    std::string wire_address() const override { return "sync@example.test"; }
  };
  a.e->set_transport(std::make_shared<WireBox>());
  Db db(dir.db("a"));
  db.exec("WITH RECURSIVE ids(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM ids WHERE n<9001) "
          "INSERT INTO locked_mail(msgid,raw) SELECT printf('%032x',n),'' FROM ids");
  CHECK_EQ(a.e->request_history()["requested"], 9001);
  auto rows = db.q("SELECT raw FROM outbox WHERE type='key_req' ORDER BY id");
  CHECK_EQ(rows.size(), 2u);
  std::set<std::string> requested;
  for (size_t i = 0; i < rows.size(); ++i) {
    auto ids = proto::read_plain_payload(proto::from_rfc822(rows[i]["raw"]))["ids"];
    CHECK_EQ(ids.size(), i == 0 ? 9000u : 1u);
    for (const auto& id : ids) requested.insert(id.get<std::string>());
  }
  CHECK_EQ(requested.size(), 9001u);
}

TEST(outbox_collapses_superseded_revisions_of_same_note) {
  TempDir dir;
  auto mb = std::make_shared<MemoryMailbox>("collapse");
  Engine e(dir.db("e"), Identity::generate("a", "dev"));
  const std::string id = e.note_create({{"title", "t"}, {"body", "v1"}})["dairy_id"];
  e.commit();  // rev1 queued, nothing sent yet
  e.note_update(id, {{"body", "v2"}});
  e.commit();  // rev2 supersedes the still-pending rev1
  e.set_transport(mb);
  e.sync();
  std::string cur;
  int rev1 = 0, rev2 = 0;
  for (auto& f : mb->fetch_new(cur, {}).mails) {
    auto m = proto::from_rfc822(f.raw);
    if (m.get("REV") == "1") ++rev1;
    if (m.get("REV") == "2") ++rev2;
  }
  CHECK_EQ(rev1, 0);
  CHECK_EQ(rev2, 1);
}

TEST(dropped_superseded_mails_do_not_phantom_conflict) {
  TempDir d;
  Device a(d, "a", "gap"), b(d, "b", "gap");
  trust_each_other(a, b);
  const std::string id = a.e->note_create({{"title", "t"}, {"body", "v1"}})["dairy_id"];
  a.sync();
  b.sync();  // b has rev1
  a.e->note_update(id, {{"body", "v2"}});
  a.e->commit();  // rev2 queued
  a.e->note_update(id, {{"body", "v3"}});
  a.e->commit();  // rev3 supersedes rev2; its still-pending mails are dropped, so b never sees rev2
  a.sync();
  b.sync();
  CHECK_EQ(b.e->note_get(id)["body"], "v3");
  CHECK_EQ(b.e->note_versions(id).size(), (size_t)2);  // revs 1 and 3, hole at 2
  CHECK(!b.e->note_get(id)["conflict"].get<bool>());   // rev3 declares rev1+rev2: no phantom heads
}

TEST(stale_pending_pairings_expire_from_the_list) {
  TempDir d;
  Engine e(d.db("e"), Identity::generate("a", "dev"));
  const auto pendings = [&] {
    int n = 0;
    for (const auto& d : e.devices()) if (d.contains("pairing_id")) ++n;
    return n;
  };
  e.ingest_pairing(wire::make_hello(Identity::generate("b", "peer")));
  CHECK_EQ(pendings(), 1);
  CHECK_EQ(e.status()["devices_pending"], 1);
  // A never-engaged pairing older than the stale window is dead mailbox history: hidden, still kept.
  Db(d.db("e")).q("UPDATE pairings SET first_seen=?", {now_unix() - 8 * 86400});
  CHECK_EQ(pendings(), 0);
  CHECK_EQ(e.status()["devices_pending"], 0);
  Db(d.db("e")).q("UPDATE pairings SET identity_payload='{}'");
  CHECK_EQ(pendings(), 1);  // a pairing carrying a proof stays actionable
}

TEST(purge_mail_state_clears_transport_tables_but_keeps_identity) {
  TempDir dir;
  Device a(dir, "a", "purgebox"), b(dir, "b", "purgebox");
  trust_each_other(a, b);
  a.e->note_create({{"title", "keep"}, {"body", "v1"}});
  a.e->commit();
  a.sync();
  b.sync();
  Db db(dir.db("a"));
  CHECK(db.q("SELECT COUNT(*) c FROM outbox")[0]["c"].get<int>() > 0);
  a.e->purge_mail_state();
  // Transport-scoped tables are empty afterwards.
  for (const char* t : {"outbox", "raw_messages", "pending", "locked_mail", "mail_keys",
                        "key_requests", "late_join", "late_join_sent", "announces", "chunks"})
    CHECK_EQ(db.q(std::string("SELECT COUNT(*) c FROM ") + t)[0]["c"].get<int>(), 0);
  CHECK_EQ(db.q("SELECT COUNT(*) c FROM meta WHERE k LIKE 'cursor:%'")[0]["c"].get<int>(), 0);
  // Identity data survives: the note, the merged revision history and the trusted peer.
  CHECK(db.q("SELECT COUNT(*) c FROM notes")[0]["c"].get<int>() > 0);
  CHECK(db.q("SELECT COUNT(*) c FROM revisions")[0]["c"].get<int>() > 0);
  CHECK(db.q("SELECT COUNT(*) c FROM devices")[0]["c"].get<int>() > 0);
  CHECK(trust_of(*a.e, b.e->identity().serial_no()) != "absent");
  CHECK_EQ(a.e->status()["outbox_unsent"].get<int>(), 0);
}

TEST(certificates_100_year_chain) {
  Identity id = Identity::generate("acct", "dev");
  cert::Info ca = cert::parse(id.ca_cert), dev = cert::parse(id.dev_cert);
  CHECK(ca.is_ca);
  CHECK(!dev.is_ca);
  CHECK_EQ(id.serial_no(), cert::fingerprint(id.ca_cert));
  CHECK_EQ(id.serial_no().rfind("sha256_", 0), (size_t)0);
  const int64_t years = (ca.not_after - ca.not_before) / (365 * 86400LL);
  CHECK(years >= 99 && years <= 101);
  cert::verify_chain(id.dev_cert, id.ca_cert, now_unix());
  CHECK_THROWS_CODE(cert::verify_chain(id.dev_cert, id.ca_cert, ca.not_after + 86400), "CERT_EXPIRED");
  Identity other = Identity::generate("acct", "other");
  CHECK_THROWS_CODE(cert::verify_chain(id.dev_cert, other.ca_cert, now_unix()), "CERT_ISSUER_MISMATCH");
  CHECK_THROWS_CODE(cert::verify_chain(id.ca_cert, id.ca_cert, now_unix()), "CERT_DEVICE_IS_CA");
}

TEST(identity_blob_roundtrip) {
  Identity id = Identity::generate("acct", "dev");
  Identity back = Identity::from_secret_blob(id.to_secret_blob());
  CHECK_EQ(back.serial_no(), id.serial_no());
  CHECK_EQ(back.cert_fp(), id.cert_fp());
  CHECK(back.local_key == id.local_key);
}

// ---- protocol ----------------------------------------------------------------------------------------------------
TEST(rfc822_roundtrip_signature_and_aad_binding) {
  Identity id = Identity::generate("acct", "dev");
  Bytes dek = random_bytes(32);
  proto::Message m = proto::make_message("a@x", "b@x", proto::kEnvelopeCode, id.serial_no(), "note_1", 3, "corr_1");
  CHECK_EQ(m.subject.rfind("[DAIRY] note_1-", 0), (size_t)0);
  json entries = json::array({{{"target_serial_no", "x"}, {"alg", "a"}, {"enc", "e"}, {"wrapped_dek", "w"}, {"info", "i"}}});
  proto::seal_envelope(m, dek, {{"title", "secret title"}}, entries);
  proto::sign(m, id.dev_secret);
  std::string raw = proto::to_rfc822(m);
  CHECK(raw.find("secret title") == std::string::npos);
  CHECK(raw.find("Subject: [DAIRY] note_1-") != std::string::npos);
  proto::Message back = proto::from_rfc822(raw);
  const Bytes pub = cert::parse(id.dev_cert).ed25519_pub;
  auto sealed_mail = wire::write_mail(wire::seal(wire::pack_message(m), {id.enc_pub}), "a@x", "b@x");
  auto inner = wire::unpack_message(wire::open(wire::read_mail(sealed_mail), id.enc_secret).value());
  CHECK_EQ(inner.message_id, m.message_id);
  CHECK_EQ(proto::signing_input(inner), proto::signing_input(m));
  CHECK(proto::verify_signature(inner, pub));
  CHECK_EQ(proto::open_envelope_meta(inner, dek)["title"], "secret title");
  CHECK(proto::verify_signature(back, pub));
  CHECK_EQ(proto::open_envelope_meta(back, dek)["title"], "secret title");
  proto::Message swapped = back;
  swapped.shell["entries"][0]["target_serial_no"] = "y";  // DEK entries are covered by the signature
  CHECK(!proto::verify_signature(swapped, pub));
  back.h["REV"] = "4";
  CHECK(!proto::verify_signature(back, pub));
  CHECK_THROWS_CODE(proto::open_envelope_meta(back, dek), "AEAD_AUTH_FAILED");
}

TEST(body_mail_has_no_json_and_is_compressed_then_encrypted) {
  Identity id = Identity::generate("acct", "dev");
  Bytes dek = random_bytes(32);
  proto::Message m = proto::make_message("a@x", "b@x", proto::kMailChunk, id.serial_no(), "note_1", 1, "corr_1");
  m.h["CHUNK-ID"] = uuid4();
  m.h["CHUNK"] = "1";
  m.h["CHUNK-TOTAL"] = "1";
  Bytes plain = to_bytes(std::string(20000, 'a') + "SECRET");
  const std::string zip = proto::seal_chunk(m, dek, plain);
  CHECK_EQ(proto::open_chunk(wire::unpack_message(wire::pack_message(m)), dek, zip, plain.size()), plain);
  CHECK_EQ(zip, "deflate");
  CHECK(m.body.size() < 1000);  // compressed before encryption
  const std::string raw = proto::to_rfc822(m);
  CHECK(raw.find("Content-Type: application/octet-stream") != std::string::npos);
  const std::string wire = raw.substr(raw.find("\r\n\r\n") + 4);
  CHECK_EQ(b64_decode(wire), m.body);  // body is base64 exactly once: nonce || ciphertext || tag, no JSON shell
  CHECK(raw.find("SECRET") == std::string::npos);
  proto::Message back = proto::from_rfc822(raw);
  CHECK_EQ(proto::open_chunk(back, dek, zip, plain.size()), plain);
  back.h["CHUNK"] = "2";
  CHECK_THROWS_CODE(proto::open_chunk(back, dek, zip, plain.size()), "AEAD_AUTH_FAILED");
  Bytes noise = random_bytes(4096);
  proto::Message n = proto::make_message("a@x", "b@x", proto::kMailChunk, id.serial_no(), "note_1", 1, "corr_1");
  CHECK_EQ(proto::seal_chunk(n, dek, noise), "none");  // incompressible data is sent as is
}

TEST(pubkey_announce_validation) {
  Identity id = Identity::generate("acct", "dev");
  json p = proto::make_pubkey_announce(id, json::array());
  proto::DeviceRecord r = proto::parse_pubkey_announce(p, now_unix());
  CHECK_EQ(r.serial_no, id.serial_no());
  json bad = p;
  bad["serial_no"] = "sha256_" + std::string(64, '0');
  CHECK_THROWS_CODE(proto::parse_pubkey_announce(bad, now_unix()), "SERIAL_NO_MISMATCH");
  Identity other = Identity::generate("acct", "other");
  json mixed = p;
  mixed["device_cert"]["der"] = b64_encode(other.dev_cert);
  mixed["device_cert"]["cert_fp"] = other.cert_fp();
  CHECK_THROWS_CODE(proto::parse_pubkey_announce(mixed, now_unix()), "CERT_ISSUER_MISMATCH");
}

// ---- engine: single device ---------------------------------------------------------------------------------------
TEST(single_device_note_lifecycle_and_idempotent_sync) {
  TempDir d;
  Device a(d, "a", "single");
  json n = a.e->note_create({{"title", "Hello"}, {"body", "- [ ] one\n- [x] two\nworld"}, {"tags", {"x"}}});
  CHECK_EQ(n["sync_state"], "pending");
  CHECK_EQ(n["todo_total"], 2);
  CHECK_EQ(n["todo_done"], 1);
  const std::string id = n["dairy_id"];
  json r = a.sync();
  CHECK_EQ(r["push"]["committed"], 1);
  json got = a.e->note_get(id);
  CHECK_EQ(got["rev"], 1);
  CHECK_EQ(got["sync_state"], "synced");
  CHECK_EQ(got["decrypt_state"], "ready");
  CHECK(!got["conflict"].get<bool>());
  // syncing again re-reads own mails from the mailbox without duplicating anything
  a.sync();
  CHECK_EQ(a.e->note_list(json::object()).size(), (size_t)1);
  a.e->note_update(id, {{"body", "changed"}});
  a.sync();
  CHECK_EQ(a.e->note_get(id)["rev"], 2);
  CHECK_EQ(a.e->note_get(id)["body"], "changed");
  CHECK_EQ(a.e->status()["corrupt_messages"], 0);
}

TEST(empty_unsynced_note_is_discarded_on_delete) {
  TempDir d;
  Device a(d, "a", "discard");
  json n = a.e->note_create(json::object());
  CHECK(a.e->note_delete(n["dairy_id"])["discarded"].get<bool>());
  CHECK_EQ(a.e->note_list(json::object()).size(), (size_t)0);
  CHECK_EQ(a.e->commit()["committed"], 0);
}

TEST(note_content_is_encrypted_at_rest) {
  TempDir d;
  {
    Device a(d, "a", "enc");
    a.e->note_create({{"title", "TOPSECRET-TITLE"}, {"body", std::string(200, 'x') + "TOPSECRET-TAIL"}});
    a.sync();
  }
  std::ifstream f(d.db("a"), std::ios::binary);
  std::string all((std::istreambuf_iterator<char>(f)), {});
  std::ifstream w(d.db("a") + "-wal", std::ios::binary);
  all += std::string((std::istreambuf_iterator<char>(w)), {});
  // Metadata columns (title/folder/tags/link info + todo counts) are plaintext by design for indexed
  // retrieval; the note body (incl. its summary) must be ciphertext only.
  CHECK(all.find("TOPSECRET-TAIL") == std::string::npos);
  CHECK(all.find("TOPSECRET-TITLE") != std::string::npos);
}

TEST(engine_reopens_with_same_identity_and_data) {
  TempDir d;
  Identity id = Identity::generate("acct", "persist");
  std::string note_id;
  {
    Engine e(d.db("p"), id);
    note_id = e.note_create({{"title", "kept"}, {"body", "body"}})["dairy_id"];
  }
  Engine again(d.db("p"), Identity::from_secret_blob(id.to_secret_blob()));
  CHECK_EQ(again.note_get(note_id)["title"], "kept");
}

static std::string read_db_files(const std::string& path) {
  std::string all;
  for (const char* suffix : {"", "-wal"}) {
    std::ifstream f(path + suffix, std::ios::binary);
    all += std::string((std::istreambuf_iterator<char>(f)), {});
  }
  return all;
}

TEST(sqlcipher_encrypts_whole_database_and_migrates_plaintext) {
  TempDir d;
  const std::string key(64, 'a');
  Identity id = Identity::generate("acct", "cipher");
  std::string note_id;
  {
    // Created unencrypted (pre-encryption install): metadata columns are visible on disk.
    Engine e(d.db("c"), id);
    note_id = e.note_create({{"title", "PLAIN-TITLE"}, {"folder", "PLAIN-FOLDER"}, {"tags", {"PLAIN-TAG"}}})["dairy_id"];
  }
  CHECK(read_db_files(d.db("c")).find("PLAIN-TITLE") != std::string::npos);
  EngineOptions o;
  o.db_key = key;
  {
    // First keyed open migrates in place; data survives.
    Engine e(d.db("c"), Identity::from_secret_blob(id.to_secret_blob()), o);
    CHECK_EQ(e.note_get(note_id)["title"], "PLAIN-TITLE");
    e.note_create({{"title", "NEW-TITLE"}, {"folder", "NEW-FOLDER"}});
  }
  const std::string disk = read_db_files(d.db("c"));
  CHECK(disk.find("PLAIN-TITLE") == std::string::npos);
  CHECK(disk.find("PLAIN-FOLDER") == std::string::npos);
  CHECK(disk.find("NEW-TITLE") == std::string::npos);
  CHECK(disk.find("SQLite format 3") == std::string::npos);
  // Reopen with the key works; a wrong key is rejected rather than treated as plaintext.
  Engine again(d.db("c"), Identity::from_secret_blob(id.to_secret_blob()), o);
  CHECK_EQ(again.note_list(json::object({{"folder", "NEW-FOLDER"}})).size(), (size_t)1);
  EngineOptions bad;
  bad.db_key = std::string(64, 'b');
  bool rejected = false;
  try {
    Engine wrong(d.db("c"), Identity::from_secret_blob(id.to_secret_blob()), bad);
  } catch (const Error& e) {
    rejected = std::string(e.code) == "DB_KEY";
  }
  CHECK(rejected);
}

// ---- engine: chunking and delivery faults ------------------------------------------------------------------------
TEST(create_and_edit_are_complete_diaries_and_an_older_delivery_cannot_overwrite) {
  TempDir d;
  Device a(d, "a", "chunks");
  Device b(d, "b", "chunks");
  trust_each_other(a, b);
  std::string body;
  for (int i = 0; i < 40; ++i) body += "line " + std::to_string(i) + " 日本語 ✓\n";
  const std::string id = a.e->note_create({{"title", "big"}, {"body", body}})["dairy_id"];
  MemoryMailbox box("chunks");
  const size_t before = box.size();
  a.e->push();
  a.e->note_update(id, {{"body", body + "edited"}});
  a.e->push();
  CHECK_EQ(box.size() - before, 2u);
  std::string cursor = std::to_string(before);
  for (const auto& f : box.fetch_new(cursor, {}).mails) {
    auto m = proto::from_rfc822(f.raw);
    CHECK_EQ(m.type(), proto::kEnvelopeCode);
    CHECK_EQ(m.get("ID"), id);
  }
  box.swap_messages(before, before + 1);
  b.e->pull();
  json nb = b.e->note_get(id);
  CHECK_EQ(nb["decrypt_state"], "ready");
  CHECK_EQ(nb["body"], body + "edited");
  CHECK_EQ(b.e->note_list(json::object()).size(), 1u);
  CHECK_EQ(b.e->status()["corrupt_messages"], 0);
}

TEST(missing_chunk_keeps_note_incomplete_until_it_arrives) {
  TempDir d;
  Device a(d, "a", "missing");
  Device b(d, "b", "missing");
  trust_each_other(a, b);
  std::string body(450, 'x');
  const std::string id = a.e->note_create({{"title", "t"}, {"body", body}})["dairy_id"];
  // Build an old multipart fixture from a signed diary, independent of the current writer.
  auto capture = std::make_shared<MemoryMailbox>("missing-author-out");
  a.e->set_transport(capture);
  a.e->push();
  MemoryMailbox out("missing-author-out");
  std::string cur;
  std::vector<std::string> mails;
  for (auto& f : out.fetch_new(cur, {}).mails) mails.push_back(f.raw);
  proto::Message chunk;
  for (const auto& raw : mails) {
    auto env = proto::from_rfc822(raw);
    if (env.type() != proto::kEnvelopeCode) continue;
    auto serial = a.e->identity().serial_no(), corr = env.get("CORR-ID");
    Bytes dek;
    for (const auto& entry : env.shell["entries"])
      if (entry["target_serial_no"] == serial)
        dek = proto::unwrap_dek_entry(entry, a.e->identity().enc_secret, id, 1, corr, serial);
    auto p = proto::open_envelope_meta(env, dek);
    p.erase("body");
    chunk = proto::make_message("a@test", "b@test", proto::kMailChunk, serial, id, 1, corr);
    chunk.h["CHUNK-ID"] = uuid4();
    chunk.h["CHUNK"] = chunk.h["CHUNK-TOTAL"] = "1";
    auto zip = proto::seal_chunk(chunk, dek, to_bytes(body));
    chunk.h["CHUNK-SHA256"] = sha256_hex(chunk.body);
    p["chunk_total"] = 1;
    p["chunks"] = {{{"chunk_index", 1}, {"chunk_id", chunk.get("CHUNK-ID")}, {"cipher_sha256", chunk.get("CHUNK-SHA256")},
                    {"zip", zip}, {"plain_size", body.size()}, {"plain_sha256", sha256_hex(body)}}};
    p["items"] = {{{"kind", "body"}, {"chunk_indexes", {1}}, {"plain_sha256", sha256_hex(body)}}};
    auto entries = env.shell["entries"];
    proto::seal_envelope(env, dek, p, entries);
    proto::sign(env, a.e->identity().dev_secret);
    CHECK_EQ(b.e->ingest(proto::to_rfc822(env)), "stored");
  }
  json nb = b.e->note_get(id);
  CHECK_EQ(nb["decrypt_state"], "waiting_chunks");
  CHECK(b.e->note_list(json::object()).at(0)["placeholder"].get<bool>());  // no truncated content is exposed
  b.e->ingest(proto::to_rfc822(chunk));
  CHECK_EQ(b.e->note_get(id)["body"], body);
}

TEST(tampered_payload_is_rejected_and_reported) {
  TempDir d;
  Device a(d, "a", "tamper");
  Device b(d, "b", "tamper");
  trust_each_other(a, b);
  a.e->note_create({{"title", "t"}, {"body", "b"}});
  auto cap = std::make_shared<MemoryMailbox>("tamper-out");
  a.e->set_transport(cap);
  a.e->push();
  MemoryMailbox out("tamper-out");
  std::string cur;
  for (auto& f : out.fetch_new(cur, {}).mails) {
    std::string raw = f.raw;
    proto::Message m = proto::from_rfc822(raw);
    if (m.type() == proto::kEnvelopeCode) {
      Bytes ct = b64_decode(m.shell["meta"]);
      ct[3] ^= 0x55;
      m.shell["meta"] = b64_encode(ct);  // signature no longer covers the metadata
      raw = proto::to_rfc822(m);
    }
    b.e->ingest(raw);
  }
  CHECK(b.e->status()["corrupt_messages"].get<int>() >= 1);
  CHECK_EQ(b.e->note_list(json::object()).size(), (size_t)0);
}

TEST(message_from_unknown_sender_waits_for_its_announce) {
  TempDir d;
  Device a(d, "a", "unk");
  Device b(d, "b", "unk-b");
  b.e->set_transport(std::make_shared<MemoryMailbox>("unk"));
  trust_each_other(a, b);
  auto cap = std::make_shared<MemoryMailbox>("unk-out");
  Device c(d, "c", "unk-c");
  c.e->set_transport(cap);
  c.e->push();  // announce only (c is unknown to a and b)
  c.e->note_create({{"title", "from c"}, {"body", "x"}});
  c.e->push();
  MemoryMailbox out("unk-out");
  std::string cur;
  std::vector<std::string> mails;
  for (auto& f : out.fetch_new(cur, {}).mails) mails.push_back(f.raw);
  for (size_t i = mails.size(); i-- > 0;) a.e->ingest(mails[i]);  // announce arrives last
  CHECK_EQ(trust_of(*a.e, c.e->identity().serial_no()), "pending");
  CHECK_EQ(a.e->note_list(json::object()).size(), (size_t)0);
  CHECK(a.e->status()["pending_messages"].get<int>() > 0);
  a.e->device_approve(c.e->identity().serial_no());
  json list = a.e->note_list(json::object());
  CHECK_EQ(list.size(), (size_t)1);
  CHECK_EQ(list[0]["decrypt_state"], "no_key");  // c never wrapped the DEK for a: readable only after a late-join exchange
  CHECK_EQ(a.e->status()["pending_messages"], 0);
}

// ---- engine: multi device ----------------------------------------------------------------------------------------
TEST(late_joining_device_gets_history_after_approval) {
  TempDir d;
  Device a(d, "a", "late");
  const std::string id = a.e->note_create({{"title", "old"}, {"body", "before b existed"}})["dairy_id"];
  a.sync();
  Device b(d, "b", "late");
  b.sync();
  a.sync();
  CHECK_EQ(trust_of(*a.e, b.e->identity().serial_no()), "pending");
  b.sync();
  json nb = b.e->note_list(json::object());
  CHECK_EQ(nb.size(), (size_t)0);  // a's mails are pending_trust on b
  b.e->device_approve(a.e->identity().serial_no());
  CHECK_EQ(b.e->note_list(json::object()).at(0)["decrypt_state"], "no_key");
  b.e->request_history();
  b.sync();
  a.sync();               // a sees the request but b is not trusted yet -> no key handed out
  CHECK_EQ(b.sync()["pull"]["fetched"], 0);
  CHECK_EQ(b.e->note_list(json::object()).at(0)["decrypt_state"], "no_key");
  a.e->device_approve(b.e->identity().serial_no());
  a.sync();
  b.sync();
  CHECK_EQ(b.e->note_get(id)["body"], "before b existed");
  CHECK_EQ(b.e->note_get(id)["decrypt_state"], "ready");
}

TEST(late_join_history_deks_arrive_batched) {
  TempDir d;
  Device a(d, "a", "batch");
  const std::string id1 = a.e->note_create({{"title", "one"}, {"body", "first note"}})["dairy_id"];
  const std::string id2 = a.e->note_create({{"title", "two"}, {"body", "second note"}})["dairy_id"];
  a.sync();
  Device b(d, "b", "batch");
  b.sync();  // b sees a's announce; a's envelopes wait as pending_trust
  a.sync();
  b.e->device_approve(a.e->identity().serial_no());  // a's revisions land stored but sealed -> no_key
  a.e->device_approve(b.e->identity().serial_no());
  b.sync();  // pull auto-sends late_join_envelope_req for both sealed revisions
  a.sync();  // a answers both requests inside a single batched envelope_update
  b.sync();
  CHECK_EQ(b.e->note_get(id1)["body"], "first note");
  CHECK_EQ(b.e->note_get(id2)["body"], "second note");
  CHECK_EQ(b.e->note_get(id1)["decrypt_state"], "ready");
}

TEST(approved_device_gets_history_resent_when_mailbox_lost_it) {
  TempDir d;
  Device a(d, "a", "resend");
  const std::string id = a.e->note_create({{"title", "kept"}, {"body", "v1"}})["dairy_id"];
  a.sync();
  a.e->note_update(id, {{"body", "v2"}});
  const std::string gone = a.e->note_create({{"title", "gone"}, {"body", "x"}})["dairy_id"];
  a.sync();
  a.e->note_delete(gone);
  a.sync();
  MemoryMailbox("resend").expunge_all();  // the provider / user removed every old mail from the INBOX
  Device b(d, "b", "resend");
  b.sync();
  a.sync();
  a.e->device_approve(b.e->identity().serial_no());  // a re-sends its head revisions plus b's DEKs
  a.sync();
  // Envelopes are merged into a single batched envelope_update, not forwarded one mail per revision.
  {
    MemoryMailbox mb("resend");
    std::string cur;
    std::map<std::string, int> types;
    for (auto& f : mb.fetch_new(cur, {}).mails) types[proto::from_rfc822(f.raw).type()]++;
    CHECK_EQ(types[proto::kEnvelopeCode], 0);
    CHECK_EQ(types[proto::kEnvelopeUpdate], 1);
  }
  b.sync();
  CHECK_EQ(b.e->note_list(json::object()).size(), (size_t)0);  // a is still pending on b
  b.e->device_approve(a.e->identity().serial_no());
  CHECK_EQ(b.e->note_get(id)["body"], "v2");
  CHECK_EQ(b.e->note_get(id)["decrypt_state"], "ready");
  CHECK_EQ(b.e->note_list(json::object()).size(), (size_t)1);
  CHECK_EQ(b.e->note_list({{"trash", true}}).size(), (size_t)1);
  CHECK_EQ(b.e->status()["pending_messages"], 0);
}

TEST(relayed_history_lets_new_device_learn_the_origin) {
  TempDir d;
  Device a(d, "a", "relayed"), c(d, "c", "relayed");
  trust_each_other(a, c);
  const std::string id = c.e->note_create({{"title", "c note"}, {"body", "from c"}})["dairy_id"];
  c.sync();
  a.sync();  // a holds c's revision
  MemoryMailbox("relayed").expunge_all();  // every old mail gone, including c's announce
  Device b(d, "b", "relayed");
  b.sync();
  a.sync();
  a.e->device_approve(b.e->identity().serial_no());  // a relays c's announce, then the batched history
  a.sync();
  b.sync();                      // b learns c via the relayed announce; a's mails wait as pending_trust
  b.e->device_approve(a.e->identity().serial_no());  // a's endorsement of c promotes c on b, mail replays
  CHECK_EQ(b.e->note_get(id)["body"], "from c");
  CHECK_EQ(b.e->note_get(id)["decrypt_state"], "ready");
  CHECK_EQ(b.e->status()["pending_messages"], 0);
}

TEST(trust_is_transitive_through_endorsement) {
  TempDir d;
  Device a(d, "a", "trans"), b(d, "b", "trans"), c(d, "c", "trans");
  trust_each_other(a, b);
  c.sync();
  a.sync();
  b.sync();
  CHECK_EQ(trust_of(*b.e, c.e->identity().serial_no()), "pending");
  a.e->device_approve(c.e->identity().serial_no());  // a endorses c
  a.sync();
  b.sync();
  CHECK_EQ(trust_of(*b.e, c.e->identity().serial_no()), "trusted");
}

TEST(revoked_device_is_ignored) {
  TempDir d;
  Device a(d, "a", "rev"), b(d, "b", "rev");
  trust_each_other(a, b);
  a.e->device_revoke(b.e->identity().serial_no());
  b.e->note_create({{"title", "x"}, {"body", "y"}});
  b.sync();
  a.sync();
  CHECK_EQ(a.e->note_list(json::object()).size(), (size_t)0);
  a.e->note_create({{"title", "after revoke"}, {"body", "z"}});
  a.sync();
  b.sync();
  for (const json& n : b.e->note_list(json::object())) CHECK(n["title"] != "after revoke");
}

TEST(concurrent_edits_create_a_conflict_that_can_be_resolved) {
  TempDir d;
  Device a(d, "a", "conf"), b(d, "b", "conf");
  trust_each_other(a, b);
  const std::string id = a.e->note_create({{"title", "t"}, {"body", "base"}})["dairy_id"];
  a.sync();
  b.sync();
  a.e->note_update(id, {{"body", "from a"}});
  b.e->note_update(id, {{"body", "from b"}});
  a.e->push();  // both commit rev 2 with base_rev 1 before seeing each other
  b.e->push();
  a.sync();
  b.sync();
  a.sync();
  CHECK(a.e->note_get(id)["conflict"].get<bool>());
  CHECK(b.e->note_get(id)["conflict"].get<bool>());
  CHECK_EQ(a.e->note_get(id)["body"], b.e->note_get(id)["body"]);  // deterministic default winner on both
  CHECK_EQ(a.e->note_versions(id).size(), (size_t)3);
  a.e->note_resolve(id, {{"body", "merged"}});
  a.sync();
  b.sync();
  CHECK(!a.e->note_get(id)["conflict"].get<bool>());
  CHECK(!b.e->note_get(id)["conflict"].get<bool>());
  CHECK_EQ(b.e->note_get(id)["body"], "merged");
}

TEST(diverged_chains_conflict_on_heads_only) {
  TempDir d;
  Device a(d, "a", "fork"), b(d, "b", "fork");
  trust_each_other(a, b);
  const std::string id = a.e->note_create({{"title", "t"}, {"body", "base"}})["dairy_id"];
  a.sync();
  b.sync();
  // Chain A1->A2->A3 on a, chain A1->B2->B3->B4 on b — heads are A3 vs B4.
  a.e->note_update(id, {{"body", "a2"}}); a.e->push();
  a.e->note_update(id, {{"body", "a3"}}); a.e->push();
  b.e->note_update(id, {{"body", "b2"}}); b.e->push();
  b.e->note_update(id, {{"body", "b3"}}); b.e->push();
  b.e->note_update(id, {{"body", "b4"}}); b.e->push();
  a.sync();
  b.sync();
  a.sync();
  CHECK(a.e->note_get(id)["conflict"].get<bool>());
  CHECK(b.e->note_get(id)["conflict"].get<bool>());
  // B4 is the visible winner on both (higher rev) but the fork is still a conflict.
  CHECK_EQ(a.e->note_get(id)["body"], "b4");
  const json vs = a.e->note_versions(id);
  int head_count = 0;
  for (const auto& v : vs) if (v["is_head"].get<bool>()) ++head_count;
  CHECK_EQ(head_count, 2);
  a.e->note_resolve(id, {{"body", "merged head"}});
  a.sync();
  b.sync();
  CHECK(!a.e->note_get(id)["conflict"].get<bool>());
  CHECK(!b.e->note_get(id)["conflict"].get<bool>());
  CHECK_EQ(b.e->note_get(id)["body"], "merged head");
}

TEST(delete_uses_tombstone_and_can_be_restored) {
  TempDir d;
  Device a(d, "a", "tomb"), b(d, "b", "tomb");
  trust_each_other(a, b);
  const std::string id = a.e->note_create({{"title", "t"}, {"body", "keep me"}})["dairy_id"];
  a.sync();
  b.sync();
  a.e->note_delete(id);
  a.sync();
  b.sync();
  CHECK_EQ(b.e->note_list(json::object()).size(), (size_t)0);
  json trash = b.e->note_list({{"trash", true}});
  CHECK_EQ(trash.size(), (size_t)1);
  b.e->note_restore(id);
  b.sync();
  a.sync();
  CHECK_EQ(a.e->note_get(id)["body"], "keep me");
  CHECK(!a.e->note_get(id)["deleted"].get<bool>());
  CHECK_EQ(a.e->note_list(json::object()).size(), (size_t)1);
}

// Delivers `allowed` mails to `inner`, then fails every submission with `error`. Records each session's size.
struct FlakyTransport : Transport {
  std::shared_ptr<MemoryMailbox> inner;
  int allowed;
  std::string error;
  std::vector<size_t> sessions;
  FetchResult extra;
  FlakyTransport(std::shared_ptr<MemoryMailbox> i, int n, std::string e = "TEMPORARY") : inner(std::move(i)), allowed(n), error(std::move(e)) {}
  std::string id() const override { return inner->id(); }
  SendResult send_batch(const std::vector<std::string>& raws) override {
    sessions.push_back(raws.size());
    SendResult r;
    for (const std::string& raw : raws) {
      if (allowed-- <= 0) {
        r.error = error;
        r.message = "550 5.7.1 rejected by policy";
        return r;
      }
      inner->send(raw);
      ++r.accepted;
    }
    return r;
  }
  FetchResult fetch_new(std::string& c, const std::set<std::string>& self_ids) override {
    FetchResult r = inner->fetch_new(c, self_ids);
    r.junk_count = extra.junk_count;
    r.junk_ids = extra.junk_ids;
    return r;
  }
};

struct GatedTransport : Transport {
  std::shared_ptr<MemoryMailbox> inner;
  std::mutex m;
  std::condition_variable cv;
  bool entered = false, released = false;
  explicit GatedTransport(std::shared_ptr<MemoryMailbox> i) : inner(std::move(i)) {}
  std::string id() const override { return inner->id(); }
  void hold() {
    std::unique_lock<std::mutex> lk(m);
    entered = true;
    cv.notify_all();
    cv.wait(lk, [&] { return released; });
  }
  bool wait_entered() {
    std::unique_lock<std::mutex> lk(m);
    return cv.wait_for(lk, std::chrono::seconds(5), [&] { return entered; });
  }
  void release() {
    std::lock_guard<std::mutex> lk(m);
    released = true;
    cv.notify_all();
  }
  SendResult send_batch(const std::vector<std::string>& raws) override {
    hold();
    return inner->send_batch(raws);
  }
  FetchResult fetch_new(std::string& c, const std::set<std::string>& self_ids) override {
    hold();
    return inner->fetch_new(c, self_ids);
  }
};

TEST(local_calls_do_not_wait_for_network_io) {
  TempDir d;
  Engine e(d.db("gate"), Identity::generate("acct", "gate"));
  auto gate = std::make_shared<GatedTransport>(std::make_shared<MemoryMailbox>("gate"));
  e.set_transport(gate);
  const std::string id = e.note_create({{"title", "t"}, {"body", "b"}})["dairy_id"];
  std::thread net([&] { e.sync(); });
  CHECK(gate->wait_entered());
  auto ui = std::async(std::launch::async, [&] {
    e.status();
    e.note_update(id, {{"body", "edited while sending"}});
    return e.note_get(id)["body"].get<std::string>();
  });
  const bool responsive = ui.wait_for(std::chrono::seconds(5)) == std::future_status::ready;
  gate->release();
  net.join();
  CHECK(responsive);
  CHECK_EQ(ui.get(), "edited while sending");
  e.sync();
  CHECK_EQ(e.note_get(id)["sync_state"], "synced");
}

TEST(partial_send_is_resumable_without_duplicates) {
  TempDir d;
  Device a(d, "a", "partial"), b(d, "b", "partial");
  trust_each_other(a, b);
  std::string body(260, 'q');
  const std::string id = a.e->note_create({{"title", "t"}, {"body", body}})["dairy_id"];
  auto real = std::make_shared<MemoryMailbox>("partial");
  a.e->note_create({{"title", "second"}, {"body", "next"}});
  a.e->set_transport(std::make_shared<FlakyTransport>(real, 1));
  a.e->push();
  CHECK_EQ(a.e->status()["outbox_unsent"], 1);
  CHECK_EQ(a.e->status()["send_error"]["code"], "TEMPORARY");
  a.e->set_transport(real);
  CHECK_EQ(a.e->push()["sent"], 0);  // still backing off
  a.e->retry_now();
  a.e->push();
  CHECK_EQ(a.e->note_get(id)["sync_state"], "synced");
  b.sync();
  CHECK_EQ(b.e->note_get(id)["body"], body);
  CHECK_EQ(b.e->status()["corrupt_messages"], 0);
}



TEST(failing_mail_is_retried_never_skipped_and_blocks_the_queue) {
  TempDir d;
  Device a(d, "a", "strict");
  a.sync();
  auto real = std::make_shared<MemoryMailbox>("strict");
  auto flaky = std::make_shared<FlakyTransport>(real, 0, "REJECTED");
  a.e->set_transport(flaky);
  const std::string first = a.e->note_create({{"title", "1"}, {"body", "one"}})["dairy_id"];
  const std::string second = a.e->note_create({{"title", "2"}, {"body", "two"}})["dairy_id"];
  const size_t before = real->size();
  a.e->push();
  json st = a.e->status();
  CHECK_EQ(st["send_error"]["code"], "REJECTED");
  CHECK_EQ(st["send_error"]["message"], "550 5.7.1 rejected by policy");
  CHECK_EQ(st["send_error"]["dairy_id"], first);
  CHECK_EQ(st["outbox_unsent"], 2);
  CHECK_EQ(a.e->note_get(second)["sync_state"], "pending");  // the later note waits behind the failing mail
  a.e->push();
  CHECK_EQ(flaky->sessions.size(), (size_t)1);  // back-off: no new attempt yet
  flaky->allowed = 100;
  a.e->retry_now();
  a.e->push();
  CHECK_EQ(real->size() - before, (size_t)2);
  std::string cur = std::to_string(before);
  std::vector<std::string> order;
  for (auto& f : real->fetch_new(cur, {}).mails) order.push_back(proto::from_rfc822(f.raw).get("ID"));
  CHECK((order == std::vector<std::string>{first, second}));
  CHECK(a.e->status()["send_error"].is_null());
}

TEST(auth_failure_pauses_the_queue_until_reconfigured) {
  TempDir d;
  Device a(d, "a", "auth");
  auto real = std::make_shared<MemoryMailbox>("auth");
  auto flaky = std::make_shared<FlakyTransport>(real, 0, "AUTH_FAILED");
  a.e->set_transport(flaky);
  a.e->note_create({{"title", "t"}, {"body", "b"}});
  a.e->push();
  CHECK_EQ(a.e->status()["send_paused"], "AUTH_FAILED");
  a.e->retry_now();
  a.e->set_transport(flaky);  // e.g. new credentials
  flaky->allowed = 100;
  a.e->push();
  CHECK_EQ(a.e->status()["outbox_unsent"], 0);
  CHECK_EQ(a.e->status()["send_paused"], "");
}

TEST(queue_is_sent_in_batches_and_verified_when_seen_in_the_mailbox) {
  TempDir d;
  EngineOptions o;
  o.batch_count = 3;
  Engine e(d.db("batch"), Identity::generate("acct", "batch"), o);
  auto real = std::make_shared<MemoryMailbox>("batch");
  auto flaky = std::make_shared<FlakyTransport>(real, 1000);
  e.set_transport(flaky);
  for (int i = 0; i < 3; ++i) e.note_create({{"title", std::to_string(i)}, {"body", "x"}});
  e.push();
  CHECK_EQ(e.status()["outbox_unsent"], 0);
  CHECK_EQ(flaky->sessions.size(), 2u);
  for (size_t n : flaky->sessions) CHECK(n <= 3);
  CHECK_EQ(e.status()["outbox_verified"], 0);
  flaky->extra.junk_count = 2;
  flaky->extra.junk_ids = {"note_x"};
  e.pull();
  json st = e.status();
  CHECK_EQ(st["outbox_accepted"], 0);
  CHECK_EQ(st["outbox_verified"], 4);
  CHECK_EQ(st["junk"]["count"], 2);
  CHECK_EQ(st["junk"]["dairy_ids"][0], "note_x");
}

TEST(large_compressible_diary_fits_in_one_mail_under_5mib) {
  TempDir d;
  Device a(d, "a", "big");
  Device b(d, "b", "big");
  trust_each_other(a, b);
  std::string body;
  while (body.size() < 5 * 1024 * 1024) body += random_hex(4096) + "\n";
  const std::string id = a.e->note_create({{"title", "huge"}, {"body", body}})["dairy_id"];
  MemoryMailbox box("big");
  const size_t before = box.size();
  a.e->push();
  std::string cur = std::to_string(before);
  CHECK_EQ(box.size() - before, 1u);
  for (auto& f : box.fetch_new(cur, {}).mails) {
    CHECK(f.raw.size() <= proto::kMaxMailBytes);
    proto::Message m = proto::from_rfc822(f.raw);
    CHECK_EQ(m.get("ID"), id);
    CHECK_EQ(m.type(), proto::kEnvelopeCode);
  }
  b.e->pull();
  CHECK_EQ(b.e->note_get(id)["body"], body);
}

TEST(oversized_diary_splits_into_part_mails_below_5mib) {
  struct Mailbox : MemoryMailbox {
    Mailbox() : MemoryMailbox("split") {}
    std::string wire_address() const override { return "sync@example.test"; }
  };
  auto box = std::make_shared<Mailbox>();
  TempDir d;
  Device a(d, "a", "split"), b(d, "b", "split");
  a.e->set_transport(box);
  b.e->set_transport(box);
  auto round = [&] {
    a.sync();
    b.sync();
  };
  round();
  round();
  auto approve = [](Device& x, Device& y) { x.e->device_approve("pair:" + y.e->status()["pairing_fp"].get<std::string>()); };
  approve(a, b);
  approve(b, a);
  round();
  round();
  const std::string body = b64_encode(random_bytes(6 * 1024 * 1024));  // ~8 MiB, barely compressible
  const std::string id = a.e->note_create({{"title", "huge"}, {"body", body}})["dairy_id"];
  const size_t before = box->size();
  a.e->push();
  CHECK(box->size() - before > 3u);  // envelope + 3 part mails
  std::string cur = std::to_string(before);
  std::set<std::string> part_ids;
  for (auto& f : box->fetch_new(cur, {}).mails) {
    CHECK(f.raw.size() <= proto::kMaxMailBytes);
    const auto msg = f.raw.find("X-MSG-ID: ");
    CHECK(msg != std::string::npos);
    part_ids.insert(f.raw.substr(msg + 10, 32));
  }
  b.e->pull();
  CHECK_EQ(b.e->note_get(id)["body"], body);
  // Every part mail's outer X-MSG-ID was preassigned as its inner CHUNK-ID, so the first
  // mail's encrypted manifest can name all of them before any part is sent.
  Db db(d.db("a"));
  auto env = db.q("SELECT wire_msgid FROM outbox WHERE type='envelope_code' ORDER BY id DESC LIMIT 1").at(0);
  std::set<std::string> listed;
  for (const auto& r : db.q("SELECT raw, wire_msgid FROM outbox WHERE type='mail_chunk'")) {
    auto m = proto::from_rfc822(r["raw"]);
    CHECK_EQ(m.get("CHUNK-ID"), r["wire_msgid"].get<std::string>());
    listed.insert(r["wire_msgid"].get<std::string>());
  }
  part_ids.erase(env["wire_msgid"].get<std::string>());
  CHECK_EQ(listed, part_ids);
}

TEST(purge_removes_trashed_note_but_keeps_tombstone_deliverable) {
  TempDir d;
  Device a(d, "a", "purge"), b(d, "b", "purge");
  trust_each_other(a, b);
  const std::string id = a.e->note_create({{"title", "t"}, {"body", "bye"}})["dairy_id"];
  a.sync();
  b.sync();
  CHECK_THROWS_CODE(a.e->note_purge(id), "NOTE_NOT_DELETED");
  a.e->note_delete(id);
  a.e->commit();  // tombstone queued but not yet sent
  a.e->note_purge(id);
  CHECK_EQ(a.e->note_list(json::object({{"trash", true}})).size(), (size_t)0);
  CHECK_EQ(a.e->note_list(json::object()).size(), (size_t)0);  // no placeholder resurrected
  a.sync();
  b.sync();
  CHECK_EQ(b.e->note_list(json::object()).size(), (size_t)0);  // the queued tombstone still reached b
  CHECK_EQ(b.e->note_list(json::object({{"trash", true}})).size(), (size_t)1);
}


TEST(switching_mailbox_resets_the_fetch_cursor) {
  TempDir d;
  Device a(d, "a", "mb_a");
  const std::string id = a.e->note_create({{"title", "t"}, {"body", "hello"}})["dairy_id"];
  a.e->push();
  a.e->pull();
  CHECK_EQ(a.e->note_get(id)["sync_state"], "synced");
  // Copy every mail into another mailbox (as if the account moved to a new server).
  MemoryMailbox src("mb_a"), dst("mb_b");
  std::string cur = "0";
  FetchResult f;
  while (!(f = src.fetch_new(cur, {})).mails.empty()) {
    for (const FetchedMail& mail : f.mails) dst.send(mail.raw);
    if (f.mails.size() < 200) break;
  }
  CHECK(dst.size() > 0);
  a.e->set_transport(std::make_shared<MemoryMailbox>("mb_b"));
  const std::string id2 = a.e->note_create({{"title", "new"}, {"body", "after switch"}})["dairy_id"];
  a.e->push();
  a.e->pull();
  // Without a cursor reset the pull would resume mb_a's cursor and never see these mails.
  CHECK_EQ(a.e->note_get(id2)["sync_state"], "synced");
  CHECK_EQ(a.e->note_get(id)["body"], "hello");
}

TEST(links_resolve_by_id_and_alias) {
  TempDir d;
  Device a(d, "a", "links");
  const std::string target = a.e->note_create({{"title", "Target Note"}, {"body", "x"}})["dairy_id"];
  const std::string other = a.e->note_create({{"title", "Other"}, {"body", "y"}})["dairy_id"];
  // Links use dairy_id only; titles never resolve. Alias after | provides display text.
  const std::string src_id = a.e->note_create({{"title", "src"}, {"body", "see [[" + target + "]] and [[" + target + "|Target Note]] and [[Some Title]] and [[missing]] and [[" + other + "#sec|alias2]]"}})["dairy_id"];
  json links = a.e->note_links(src_id);
  CHECK_EQ(links.size(), (size_t)5);
  CHECK_EQ(links[0]["found"], true); CHECK_EQ(links[0]["dairy_id"], target); CHECK_EQ(links[0]["title"], "Target Note");
  CHECK_EQ(links[1]["alias"], "Target Note"); CHECK_EQ(links[1]["dairy_id"], target);
  CHECK_EQ(links[2]["found"], false);  // bare title does not resolve
  CHECK_EQ(links[3]["found"], false);
  CHECK_EQ(links[4]["dairy_id"], other);  // heading stripped, alias kept
  json back = a.e->note_backlinks(target);
  CHECK_EQ(back.size(), (size_t)1);
  CHECK_EQ(back[0]["dairy_id"], src_id);
  CHECK(a.e->note_backlinks(other).size() == 1);
  CHECK(a.e->note_links(target).size() == 0);
}

TEST(folder_prefix_and_created_range_filters) {
  TempDir d;
  Device a(d, "a", "folders");
  a.e->note_create({{"title", "root"}, {"folder", "work"}});
  a.e->note_create({{"title", "child"}, {"folder", "work/proj"}});
  a.e->note_create({{"title", "other"}, {"folder", "home"}});
  CHECK_EQ(a.e->note_list(json::object({{"folder", "work"}})).size(), (size_t)2);
  CHECK_EQ(a.e->note_list(json::object({{"folder", "work/proj"}})).size(), (size_t)1);
  CHECK_EQ(a.e->note_list(json::object({{"folder", "work/proj/x"}})).size(), (size_t)0);
  const int64_t now = std::chrono::duration_cast<std::chrono::seconds>(std::chrono::system_clock::now().time_since_epoch()).count();
  CHECK_EQ(a.e->note_list(json::object({{"created_after", now - 60}, {"created_before", now + 60}})).size(), (size_t)3);
  CHECK_EQ(a.e->note_list(json::object({{"created_after", now + 3600}})).size(), (size_t)0);
}


TEST(note_graph_returns_nodes_and_weighted_edges) {
  TempDir d;
  Device a(d, "a", "graph");
  const std::string t1 = a.e->note_create({{"title", "Alpha"}, {"body", ""}})["dairy_id"];
  const std::string t2 = a.e->note_create({{"title", "Beta"}, {"body", ""}})["dairy_id"];
  a.e->note_create({{"title", "src"}, {"body", "[[" + t1 + "]] [[" + t1 + "]] [[" + t2 + "|b]] [[missing]]"}});
  json g = a.e->note_graph();
  CHECK_EQ(g["nodes"].size(), (size_t)3);
  CHECK_EQ(g["edges"].size(), (size_t)2);
  for (const json& e : g["edges"]) {
    CHECK_EQ(e["from"], g["nodes"][2]["dairy_id"]);
    if (e["to"] == t1) CHECK_EQ(e["count"], 2);
    if (e["to"] == t2) CHECK_EQ(e["count"], 1);
  }
}

// ---- C API -------------------------------------------------------------------------------------------------------
static json api(char* s) {
  json j = json::parse(s);
  od_free(s);
  return j;
}

TEST(link_index_tracks_note_writes) {
  TempDir d;
  Device a(d, "a", "links_idx");
  const std::string t = a.e->note_create({{"title", "Alpha"}, {"body", ""}})["dairy_id"];
  const std::string s = a.e->note_create({{"title", "src"}, {"body", "[[" + t + "]]"}})["dairy_id"];
  a.e->commit();  // give both notes a revision so delete produces tombstones
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)1);
  // Links are by dairy_id: renaming the target keeps the edge intact.
  a.e->note_update(t, {{"title", "Gamma"}});
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)1);
  a.e->note_update(t, {{"title", "Alpha"}});
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)1);
  // Editing the source body rebuilds its outgoing rows.
  a.e->note_update(s, {{"body", "no links"}});
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)0);
  a.e->note_update(s, {{"body", "[[" + t + "]]"}});
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)1);
  // Delete hides the source; restore brings its links back.
  a.e->note_delete(s);
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)0);
  a.e->note_restore(s);
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)1);
  // Purging the target makes the stored dst unresolvable.
  a.e->note_delete(t);
  a.e->note_purge(t);
  CHECK_EQ(a.e->note_graph()["edges"].size(), (size_t)0);
}

TEST(c_api_end_to_end_json_contract) {
  TempDir d;
  json gen = api(od_identity_generate("acct_api", "api-device"));
  CHECK(gen.contains("ok"));
  const std::string blob = gen["ok"]["secret_blob"];
  char* err = nullptr;
  od_core* c = od_open(d.db("api").c_str(), blob.c_str(), "{\"chunk_size\":64}", &err);
  CHECK(c != nullptr);
  CHECK(api(od_use_memory_transport(c, "api-box")).contains("ok"));
  json n = api(od_note_create(c, "{\"title\":\"t\",\"body\":\"hello api\"}"));
  const std::string id = n["ok"]["dairy_id"];
  CHECK(api(od_sync(c)).contains("ok"));
  CHECK_EQ(api(od_note_get(c, id.c_str()))["ok"]["body"], "hello api");
  json missing = api(od_note_get(c, "nope"));
  CHECK_EQ(missing["error"]["code"], "NOTE_NOT_FOUND");
  CHECK_EQ(api(od_note_list(c, nullptr))["ok"].size(), (size_t)1);
  od_core* bad = od_open(d.db("bad").c_str(), "###", nullptr, &err);
  CHECK(bad == nullptr);
  CHECK(err != nullptr);
  od_free(err);
  od_close(c);
}

// ---- oauth -----------------------------------------------------------------------------------------------------

TEST(oauth_pkce_and_provider_config) {
  const json pkce = mail::oauth_pkce();
  const std::string verifier = pkce["verifier"];
  CHECK_EQ(verifier.size(), (size_t)86);  // 64 random bytes, unpadded base64url
  CHECK(verifier.find('=') == std::string::npos);
  CHECK_EQ(pkce["challenge"].get<std::string>(), b64url_encode(sha256(to_bytes(verifier))));
  const json g = mail::oauth_config("gmail");
  CHECK(g["client_id"].get<std::string>().find(".apps.googleusercontent.com") != std::string::npos);
  CHECK(g["redirect_uri"].get<std::string>().find("http://localhost") == 0);
  const json m = mail::oauth_config("microsoft");
  CHECK(m["scope"].get<std::string>().find("IMAP.AccessAsUser.All") != std::string::npos);
  // Outlook sends through Graph: the grant covers Mail.Send and no longer asks for SMTP.Send.
  CHECK(m["scope"].get<std::string>().find("https://graph.microsoft.com/Mail.Send") != std::string::npos);
  CHECK(m["scope"].get<std::string>().find("SMTP.Send") == std::string::npos);
  CHECK_THROWS_CODE(mail::oauth_config("yahoo"), "BAD_CONFIG");
}

TEST(mail_config_auth_field) {
  json cfg = json::parse(R"({"smtp":{"host":"h.test","port":465},"imap":{"host":"h.test","port":993},"username":"u@x.test"})");
  CHECK_EQ(mail::Config::parse(cfg).auth, "password");  // default keeps existing accounts working
  CHECK_EQ(mail::Config::parse(cfg).receive, "imap");
  cfg["receive"] = "unknown";
  CHECK_THROWS_CODE(mail::Config::parse(cfg), "BAD_CONFIG");
  cfg.erase("receive");
  cfg["auth"] = "xoauth2";
  CHECK_EQ(mail::Config::parse(cfg).auth, "xoauth2");
  cfg["auth"] = "bogus";
  CHECK_THROWS_CODE(mail::Config::parse(cfg), "BAD_CONFIG");
}

TEST(mail_config_graph_send) {
  json cfg = json::parse(R"({"imap":{"host":"outlook.office365.com","port":993},"username":"u@outlook.test",
                             "auth":"xoauth2","send":"graph"})");
  CHECK_EQ(mail::Config::parse(cfg).send, "graph");  // no smtp block needed
  cfg.erase("send");
  bool threw = false;  // default smtp send still requires the smtp block
  try {
    mail::Config::parse(cfg);
  } catch (const std::exception&) {
    threw = true;
  }
  CHECK(threw);
  cfg["send"] = "graph";
  cfg["auth"] = "password";
  CHECK_THROWS_CODE(mail::Config::parse(cfg), "BAD_CONFIG");  // Graph only takes OAuth2 credentials
  cfg["auth"] = "xoauth2";
  cfg["send"] = "pigeon";
  CHECK_THROWS_CODE(mail::Config::parse(cfg), "BAD_CONFIG");
  if (mail::available()) {
    cfg["send"] = "graph";
    // A bare bearer is not enough: Graph send needs separate IMAP and Graph tokens.
    CHECK_THROWS_CODE(mail::make_transport(cfg, "bearer"), "BAD_CONFIG");
    CHECK_THROWS_CODE(mail::make_transport(cfg, R"({"mail_read":"a"})"), "BAD_CONFIG");
    CHECK(mail::make_transport(cfg, R"({"mail_read":"a","mail_send":"b"})") != nullptr);
  }
}

TEST(mail_config_imap_append) {
  json cfg = json::parse(R"({"imap":{"host":"outlook.office365.com","port":993},"username":"u@outlook.test",
                             "auth":"xoauth2","send":"imap-append"})");
  mail::Config c = mail::Config::parse(cfg);
  CHECK_EQ(c.send, "imap-append");
  CHECK_EQ(c.folder, "INBOX");  // default when unset
  cfg["folder"] = "TideNode";
  CHECK_EQ(mail::Config::parse(cfg).folder, "TideNode");
  cfg["folder"] = "";
  CHECK_THROWS_CODE(mail::Config::parse(cfg), "BAD_CONFIG");
  cfg.erase("folder");
  if (mail::available()) {
    // APPEND uses only the IMAP read credential: a bare bearer works as read and send token alike.
    CHECK(mail::make_transport(cfg, "bearer") != nullptr);
    CHECK(mail::make_transport(cfg, mail::ResourceTokens{"read-token", "send-token"}.encode()) != nullptr);
  }
}

#ifdef OD_HAVE_CURL
TEST(mail_auth_selects_token_by_resource) {
  mail::Config c;
  auto auth = mail::make_authenticator(c, "password");
  CHECK_THROWS_CODE(auth->bearer(mail::Resource::mail_send), "BAD_CONFIG");
  c.auth = "xoauth2";
  auth = mail::make_authenticator(c, "one-token");
  CHECK_EQ(auth->bearer(mail::Resource::mail_read), "one-token");
  CHECK_EQ(auth->bearer(mail::Resource::mail_send), "one-token");
  c.send = "graph";
  auth = mail::make_authenticator(c, mail::ResourceTokens{"read-token", "send-token"}.encode());
  CHECK_EQ(auth->bearer(mail::Resource::mail_read), "read-token");
  CHECK_EQ(auth->bearer(mail::Resource::mail_send), "send-token");
}
#endif

TEST(composite_keeps_receive_cursor_and_reports_each_side) {
  struct Read final : mail::Receiver {
    std::string id() const override { return "mailbox-id"; }
    FetchResult fetch_new(std::string& cursor, const std::set<std::string>& self) override {
      CHECK_EQ(cursor, "before");
      cursor = "after";
      FetchResult out;
      for (const auto& id : self) out.self.emplace_back("42", id);
      return out;
    }
    void mark_processed(const std::vector<std::string>& refs) override { processed = refs; }
    void mark_failed(const std::vector<std::string>& refs) override { failed = refs; }
    json test() override { return {{"ok", true}}; }
    std::vector<std::string> processed, failed;
  };
  struct Send final : mail::Sender {
    SendResult send(const std::vector<std::string>& raws) override {
      CHECK_EQ(raws.size(), size_t(2));
      return {1, "TEMPORARY", "second submission delayed"};
    }
    json test() override { throw Error("AUTH_FAILED", "denied"); }
  };
  auto r = std::make_unique<Read>();
  Read& reader = *r;
  mail::CompositeTransport transport("user@example.com", std::move(r), std::make_unique<Send>());
  CHECK_EQ(transport.id(), "mailbox-id");
  CHECK_EQ(transport.wire_address(), "user@example.com");
  auto submitted = transport.send_batch({"first", "second"});
  CHECK_EQ(submitted.accepted, size_t(1));
  CHECK_EQ(submitted.error, "TEMPORARY");
  std::string cursor = "before";
  auto fetched = transport.fetch_new(cursor, {"first"});
  CHECK_EQ(cursor, "after");
  CHECK_EQ(fetched.self.at(0).second, "first");
  transport.mark_processed({"42"});
  transport.mark_failed({"43"});
  CHECK_EQ(reader.processed.at(0), "42");
  CHECK_EQ(reader.failed.at(0), "43");
  const auto result = transport.test();
  CHECK_EQ(result.at("send").at("error").at("code"), "AUTH_FAILED");
  CHECK_EQ(result.at("receive").at("ok"), true);
}

TEST(graph_send_error_classes) {
  CHECK_EQ(mail::graph_error_class(401, "InvalidAuthenticationToken: expired"), "AUTH_FAILED");
  CHECK_EQ(mail::graph_error_class(403, "ErrorAccessDenied: Access is denied"), "AUTH_FAILED");
  CHECK_EQ(mail::graph_error_class(403, "ErrorExceededMessageLimit: daily limit exceeded"), "QUOTA");
  CHECK_EQ(mail::graph_error_class(413, ""), "TOO_LARGE");
  CHECK_EQ(mail::graph_error_class(429, "ApplicationThrottled: too many requests"), "TEMPORARY");
  CHECK_EQ(mail::graph_error_class(503, ""), "TEMPORARY");
  CHECK_EQ(mail::graph_error_class(400, "ErrorInvalidRecipients: bad address"), "REJECTED");
}

// ---- license ------------------------------------------------------------------------------------------------------
namespace {
std::string mint_code(const crypto::KeyPair& kp, const json& payload) {
  const std::string seg = b64url_encode(to_bytes(payload.dump()));
  return "ODL1." + seg + "." + b64url_encode(crypto::ed25519_sign(kp.secret, to_bytes(seg)));
}
}  // namespace

TEST(license_apply_binds_mailboxes) {
  TempDir d;
  const crypto::KeyPair kp = crypto::ed25519_generate();
  EngineOptions o;
  o.license_pub = kp.pub;
  Engine e(d.db("lic"), Identity::generate("acct_test", "lic"), o);

  CHECK_EQ(e.license_status().at("pro"), false);
  CHECK_THROWS_CODE(e.license_check_mail("a@x.com"), "PRO_REQUIRED");

  // Malformed / forged codes never unlock.
  CHECK_THROWS_CODE(e.license_apply("ODL2.x.y"), "LICENSE_BAD");
  CHECK_THROWS_CODE(e.license_apply("ODL1.onlyonesegment"), "LICENSE_BAD");
  const crypto::KeyPair evil = crypto::ed25519_generate();
  CHECK_THROWS_CODE(e.license_apply(mint_code(evil, {{"product", "pro"}, {"emails", json::array({"a@x.com"})}})), "LICENSE_BAD");
  CHECK_THROWS_CODE(
      e.license_apply(mint_code(kp, {{"product", "pro"}, {"emails", json::array()}})), "LICENSE_BAD");
  std::string tampered = mint_code(kp, {{"product", "pro"}, {"emails", json::array({"a@x.com"})}});
  char& flipped = tampered[tampered.size() - 10];  // not the last char: it only carries 2 significant bits
  flipped = flipped == 'A' ? 'B' : 'A';
  CHECK_THROWS_CODE(e.license_apply(tampered), "LICENSE_BAD");
  CHECK_EQ(e.license_status().at("pro"), false);

  const std::string code = mint_code(kp, {{"product", "pro"}, {"id", "o-1"}, {"emails", json::array({"a@x.com", "b@y.com"})}});
  const json st = e.license_apply("  " + code + "\n");
  CHECK_EQ(st.at("pro"), true);
  CHECK_EQ(st.at("id"), "o-1");
  CHECK_EQ(st.at("code"), code);  // kept for the add-mailbox request to the license server

  // The signed code only unlocks its bound mailboxes (case-insensitive).
  e.license_check_mail("A@X.com");
  e.license_check_mail("b@y.com");
  CHECK_THROWS_CODE(e.license_check_mail("c@z.com"), "LICENSE_EMAIL");

  // status() surfaces the license for the UI.
  CHECK_EQ(e.status().at("license").at("pro"), true);

  // A reissued code with more mailboxes replaces the record; the bound list has no size limit.
  e.license_apply(mint_code(kp, {{"product", "pro"}, {"id", "o-1"},
                                 {"emails", json::array({"a@x.com", "b@y.com", "c@z.com", "d@w.com", "e@v.com"})}}));
  e.license_check_mail("c@z.com");
  e.license_check_mail("e@v.com");
  CHECK_THROWS_CODE(e.license_check_mail("f@u.com"), "LICENSE_EMAIL");
}

TEST(license_server_code_verifies_with_compiled_in_key) {
  // Signed by OceanDiaryLcServer's key for a mailbox on a reserved domain: pins the compiled-in public key and
  // the server's code format (unpadded base64url, compact JSON) to what license_apply accepts.
  TempDir d;
  Engine e(d.db("interop"), Identity::generate("acct_test", "interop"));
  const json st = e.license_apply(
      "ODL1.eyJwcm9kdWN0IjoicHJvIiwiaWQiOiJpbnRlcm9wLXRlc3QiLCJlbWFpbHMiOlsiaW50ZXJvcEBvY2VhbmRpYXJ5LnRlc3QiXSwiaXNzdWVk"
      "IjoxNzk2ODE3NTU3fQ.G6OpLCN03Qad6NszYnWClj9Z9PeMmsyplAvRww4NerYBGS9lZ_in4uTmxE2AbELcJ4RjX2YoSzS-1gLWpDPRCw");
  CHECK_EQ(st.at("pro"), true);
  CHECK_EQ(st.at("id"), "interop-test");
  e.license_check_mail("interop@oceandiary.test");
}

int main() {
  std::setvbuf(stdout, nullptr, _IONBF, 0);  // unbuffered: keep [ok] lines when a test segfaults
  int failed_tests = 0;
  for (auto& [name, fn] : tests()) {
    int before = g_failed;
    MemoryMailbox::clear_all();
    try {
      fn();
    } catch (const std::exception& e) {
      ++g_failed;
      std::printf("    EXCEPTION: %s\n", e.what());
    }
    bool ok = g_failed == before;
    failed_tests += ok ? 0 : 1;
    std::printf("[%s] %s\n", ok ? " ok " : "FAIL", name.c_str());
  }
  std::printf("\n%zu tests, %d checks, %d failed\n", tests().size(), g_checks, g_failed);
  return g_failed ? 1 : 0;
}
