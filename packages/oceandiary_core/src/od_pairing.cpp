#include "od_engine.hpp"

namespace od {

namespace {
std::string delivery_receipt(const wire::Packet& packet, const std::string& id) {
  return sha256_hex(id + ":" + wire::route_name(packet.kind) + ":" + sha256_hex(packet.body));
}
}  // namespace

bool Engine::revoked_binding(const std::string& serial, const std::string& fp) {
  return !db_.q("SELECT 1 FROM wire_revocations WHERE serial_no=? OR fp=?", {serial, fp}).empty();
}

void Engine::exclude_peer(const std::string& serial, const std::string& fp) {
  db_.q("UPDATE devices SET trust='revoked' WHERE serial_no=?", {serial});
  db_.q("UPDATE pairings SET revoked=1,identity_payload=NULL WHERE bound_serial=? OR fp=?", {serial, fp});
  db_.q("UPDATE outbox SET state='cancelled' WHERE corr_id=? AND state IN ('pending','submitting')", {"pair:" + fp});
  db_.q("UPDATE outbox SET state='cancelled' WHERE type='key_bundle' AND corr_id=? AND state IN ('pending','submitting')", {serial});
}

// The caller verifies the issuing trusted device's signature (or has just signed locally).
std::string Engine::accept_revocation(const proto::Message& m) {
  auto payload = proto::read_plain_payload(m);
  std::string serial = payload.at("target"), fp = payload.at("fp");
  constexpr auto hex = "0123456789abcdef";
  if (serial.size() != 71 || serial.compare(0, 7, "sha256_") != 0 || serial.find_first_not_of(hex, 7) != std::string::npos ||
      fp.size() != 64 || fp.find_first_not_of(hex) != std::string::npos)
    throw Error("BAD_REVOCATION", "invalid target fingerprint");
  if (serial == id_.serial_no() || fp == pairing_fp_) return "self";
  if (auto d = device(serial); d && wire::pairing_fingerprint(d->dev_pub, d->enc_pub) != fp)
    throw Error("PAIRING_MISMATCH", "revoked keys do not match the named device");
  db_.q("INSERT OR IGNORE INTO wire_revocations(serial_no,fp,raw) VALUES(?,?,?)", {serial, fp, proto::to_rfc822(m)});
  exclude_peer(serial, fp);
  return "revoked";
}

// Rows hold logical messages locally. Wrap even pre-upgrade rows just before submission,
// so neither obsolete headers nor an obsolete list of recipients can reach SMTP.
std::string Engine::outgoing_wire(const json& row, std::string& receipt, std::string& msgid) {
  std::string raw = row.at("raw"), id;
  wire::Packet packet;
  Bytes key;
  std::string fixed_id;
  proto::Message m;
  if (row["type"] == "hello" || row["type"] == "pair_identity") {
    packet = wire::read_mail(raw);
  } else {
    m = proto::from_rfc822(raw, true);
    std::vector<Bytes> keys;
    for (const auto& peer : db_.q("SELECT DISTINCT enc_pub FROM devices WHERE trust='trusted'"))
      keys.push_back(b64_decode(peer.at("enc_pub")));
    auto token = m.get("CHUNK-ID");
    if (token.size() == 32) fixed_id = token;  // Multipart manifests preassign every outer ID.
    Bytes retry_key;
    if (!fixed_id.empty()) {
      auto found = db_.q("SELECT key_enc FROM mail_keys WHERE msgid=?", {fixed_id});
      if (!found.empty()) retry_key = b64_decode(local_open(found[0]["key_enc"]));
    }
    packet = wire::seal(wire::pack_message(m), keys, &key, retry_key.empty() ? nullptr : &retry_key);
    secure_zero(retry_key);
  }
  const auto address = transport_->wire_address();
  raw = wire::write_mail(packet, address, address, &id, fixed_id);
  if (!key.empty()) cache_note_key(id, m, key);
  secure_zero(key);
  receipt = delivery_receipt(packet, id);
  msgid = id;
  return raw;
}

std::string Engine::receive_wire(const std::string& raw) {
  try {
    std::string id;
    auto packet = wire::read_mail(raw, &id);
    auto receipt = delivery_receipt(packet, id);
    bool self = !db_.q("SELECT 1 FROM outbox WHERE wire_receipt=?", {receipt}).empty();
    if (self) {
      db_.q("UPDATE outbox SET state='verified' WHERE wire_receipt=? AND state IN ('pending','submitting','accepted')", {receipt});
      if (packet.kind != wire::Kind::sealed) return "self";
    }
    if (packet.kind != wire::Kind::sealed) return ingest_pairing(packet);
    Bytes key;
    auto bytes = wire::open(packet, id_.enc_secret, &key);
    if (!bytes) {
      if (self) return "self";
      if (id.size() == 32 && id.find_first_not_of("0123456789abcdef") == std::string::npos)
        db_.q("INSERT OR IGNORE INTO locked_mail(msgid,raw) SELECT ?,? WHERE NOT EXISTS(SELECT 1 FROM mail_keys WHERE msgid=?)", {id, raw, id});
      return "not_recipient";
    }
    auto m = wire::unpack_message(*bytes);
    cache_note_key(id, m, key);
    secure_zero(key);
    if (self) return "self";
    if (m.type() == "pair_identity") return accept_pair_identity(m);
    return ingest(proto::to_rfc822(m));  // local format for pending/replay, never transmitted
  } catch (const std::exception& e) {
    last_corrupt_reason_ = e.what();
    db_.q("INSERT OR IGNORE INTO raw_messages(message_id,type,status,reason,received_at) VALUES(?,'wire','corrupt',?,?)",
          {"raw_" + sha256_hex(raw), e.what(), now_unix()});
    return "corrupt";
  }
}

void Engine::queue_pair_packet(const wire::Packet& packet, const std::string& target) {
  std::string id;
  auto raw = wire::write_mail(packet, opt_.mail_address, opt_.mailbox_address, &id);
  db_.q("INSERT INTO outbox(message_id,dairy_id,corr_id,raw,created_at,type,size,state) VALUES(?,'',?,?,?,?,?,'pending')",
        {id, target, raw, now_unix(), packet.kind == wire::Kind::hello ? "hello" : "pair_identity", (int64_t)raw.size()});
}

// Called only inside the same transaction that records the verified identity or the user's confirmation.
void Engine::bind_pair(const std::string& fp, const proto::DeviceRecord& rec) {
  if (rec.serial_no == id_.serial_no() || wire::pairing_fingerprint(rec.dev_pub, rec.enc_pub) != fp)
    throw Error("PAIRING_MISMATCH", "certificate identity does not match pairing");
  auto known = device(rec.serial_no);
  if ((known && known->trust == "revoked") || revoked_binding(rec.serial_no, fp)) throw Error("DEVICE_REVOKED", "device was revoked");
  if (known && (known->dev_pub != rec.dev_pub || known->enc_pub != rec.enc_pub || known->account_id != rec.account_id))
    throw Error("PAIRING_MISMATCH", "cannot replace an existing device binding");
  upsert_device(rec, "trusted");
  db_.q("UPDATE devices SET trust='trusted' WHERE serial_no=?", {rec.serial_no});
  db_.q("UPDATE pairings SET bound_serial=?, identity_payload=NULL WHERE fp=?", {rec.serial_no, fp});
  db_.q("INSERT OR REPLACE INTO endorsements(target_serial,by_serial,entry) VALUES(?,?,?)",
        {rec.serial_no, id_.serial_no(), proto::make_endorsement(id_, rec).dump()});
  if (uses_wire()) {
    reevaluate_trust();
    announce();
    resend_history(rec.serial_no);
    retry_pending();
  }
}

void Engine::confirm_pair(const std::string& fp) {
  Tx tx(db_);
  auto rows = db_.q("SELECT * FROM pairings WHERE fp=? AND hello_seen", {fp});
  if (rows.empty()) throw Error("UNKNOWN_DEVICE", "unknown pairing fingerprint");
  const auto& p = rows.front();
  if (p["revoked"] == 1) throw Error("DEVICE_REVOKED", "pairing was revoked");
  if (p["checked"] == 1) return;
  db_.q("UPDATE pairings SET checked=1 WHERE fp=?", {fp});
  auto m = new_message("pair_identity");
  // This directed proof contains no endorsements, revision keys or note data.
  json payload = proto::make_pubkey_announce(id_, json::array());
  payload["approves"] = fp;  // public: binds this proof to exactly one pairing fingerprint
  proto::plain_payload(m, payload);
  proto::sign(m, id_.dev_secret);
  queue_pair_packet({wire::Kind::approve, wire::pack_message(m)}, "pair:" + fp);
  db_.q("INSERT OR IGNORE INTO approvals(fp) VALUES(?)", {fp});
  if (!p["identity_payload"].is_null())
    bind_pair(fp, proto::parse_pubkey_announce(json::parse(p["identity_payload"].get<std::string>()), now_unix()));
  tx.commit();
}

std::string Engine::ingest_pairing(const wire::Packet& packet) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  if (packet.kind == wire::Kind::approve) return ingest_approval(packet);
  if (packet.kind == wire::Kind::hello) {
    const auto keys = wire::verify_hello(packet);
    if (keys.fingerprint == pairing_fp_) return "self";
    if (revoked_binding("", keys.fingerprint)) return "revoked";
    Tx tx(db_);
    for (const auto& peer : db_.q("SELECT serial_no FROM devices WHERE enc_pub=? AND trust IN ('trusted','revoked')",
                                 {b64_encode(keys.encryption)})) {
      auto d = device(peer["serial_no"]);
      if (d->dev_pub != keys.signing) continue;
      if (d->trust == "revoked") return "revoked";
      db_.q("INSERT OR IGNORE INTO pairings(fp,enc_pub,first_seen,hello_seen,checked,bound_serial) VALUES(?,?,?,1,1,?)",
            {keys.fingerprint, b64_encode(keys.encryption), now_unix(), d->serial_no});
      tx.commit();
      return "known";
    }
    if (!db_.q("SELECT 1 FROM approvals WHERE fp=?", {keys.fingerprint}).empty()) return "approved";
    auto rows = db_.q("SELECT hello_seen, revoked FROM pairings WHERE fp=?", {keys.fingerprint});
    if (!rows.empty() && rows[0]["revoked"] == 1) return "revoked";
    if (!rows.empty() && rows[0]["hello_seen"] == 1) return "duplicate";
    db_.q("INSERT INTO pairings(fp,enc_pub,first_seen,hello_seen) VALUES(?,?,?,1) ON CONFLICT(fp) DO UPDATE SET hello_seen=1",
          {keys.fingerprint, b64_encode(keys.encryption), now_unix()});
    queue_pair_packet(wire::make_hello(id_));
    tx.commit();
    return "discovered";
  }

  auto bytes = wire::open(packet, id_.enc_secret);
  if (!bytes) return "not_recipient";
  return accept_pair_identity(wire::unpack_message(*bytes));
}

// A public approval is signed by the approver and names the approved fingerprint. Every device records it so a
// late joiner does not list already-approved requests; the approved device itself binds the approver.
std::string Engine::ingest_approval(const wire::Packet& packet) {
  std::lock_guard<std::recursive_mutex> lk(mu_);
  auto m = wire::unpack_message(packet.body);
  if (m.type() != "pair_identity" || m.get("VERSION") != "1") throw Error("BAD_PAIRING", "expected a signed pairing approval");
  auto payload = proto::read_plain_payload(m);
  auto rec = proto::parse_pubkey_announce(payload, now_unix());
  if (m.get("SERIAL-NO") != rec.serial_no || !rec.endorsements.empty() || !proto::verify_signature(m, rec.dev_pub))
    throw Error("BAD_PAIRING", "invalid pairing approval");
  const std::string fp = payload.at("approves");
  if (fp == pairing_fp_) return accept_pair_identity(m);
  db_.q("INSERT OR IGNORE INTO approvals(fp) VALUES(?)", {fp});
  return "approved";
}

std::string Engine::accept_pair_identity(const proto::Message& m) {
  if (m.type() != "pair_identity" || m.get("VERSION") != "1")
    throw Error("BAD_PAIRING", "expected a signed device identity");
  auto payload = proto::read_plain_payload(m);
  auto rec = proto::parse_pubkey_announce(payload, now_unix());
  if (m.get("SERIAL-NO") != rec.serial_no || !rec.endorsements.empty() || !proto::verify_signature(m, rec.dev_pub))
    throw Error("BAD_PAIRING", "invalid pairing identity proof");
  if (rec.serial_no == id_.serial_no()) return "self";
  auto known = device(rec.serial_no);
  if (known && known->trust == "revoked") return "revoked";
  const auto fp = wire::pairing_fingerprint(rec.dev_pub, rec.enc_pub);
  if (revoked_binding(rec.serial_no, fp)) return "revoked";
  Tx tx(db_);
  auto rows = db_.q("SELECT * FROM pairings WHERE fp=?", {fp});
  if (!rows.empty()) {
    const auto& p = rows.front();
    if (p["revoked"] == 1) return "revoked";
    if (!p["bound_serial"].is_null()) {
      if (p["bound_serial"] != rec.serial_no) throw Error("PAIRING_MISMATCH", "keys already bound to another identity");
      return "duplicate";
    }
    if (!p["identity_payload"].is_null() && json::parse(p["identity_payload"].get<std::string>()).at("serial_no") != rec.serial_no)
      throw Error("PAIRING_MISMATCH", "conflicting certificate identity");
    if (p["checked"] == 1) {
      bind_pair(fp, rec);
      tx.commit();
      return "bound";
    }
  }
  // A proof can precede its hello. Keep it invisible and untrusted until that exact key pair is confirmed.
  db_.q("INSERT INTO pairings(fp,enc_pub,first_seen,identity_payload) VALUES(?,?,?,?) "
        "ON CONFLICT(fp) DO UPDATE SET identity_payload=excluded.identity_payload",
        {fp, b64_encode(rec.enc_pub), now_unix(), payload.dump()});
  tx.commit();
  return "awaiting_confirmation";
}

}  // namespace od
