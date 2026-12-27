#include "od_engine.hpp"

namespace od {
namespace {
constexpr int64_t batch_size = 9000;

bool token(const std::string& id) {
  return id.size() == 32 && id.find_first_not_of("0123456789abcdef") == std::string::npos;
}
}  // namespace

void Engine::cache_note_key(const std::string& id, const proto::Message& m, const Bytes& key) {
  if (!token(id) || (m.type() != proto::kEnvelopeCode && m.type() != proto::kMailChunk)) return;
  db_.q("INSERT OR IGNORE INTO mail_keys VALUES(?,?,?,?,?,?)",
        {id, local_seal(b64_encode(key)), m.get("ID"), m.get("SERIAL-NO"), m.get("CORR-ID"), m.type() == proto::kEnvelopeCode ? 1 : 0});
}

// Called after sender trust and the inner signature have been checked.
std::string Engine::handle_key_mail(const proto::Message& m) {
  const auto p = proto::read_plain_payload(m);
  const std::string request = p.at("request"), target = p.at("target");
  const auto& ids = p.at("ids");
  bool reply = m.type() == "key_bundle";
  if (!token(request) || !ids.is_array() || ids.empty() || ids.size() > batch_size ||
      (!reply && target != m.get("SERIAL-NO")))
    throw Error("BAD_REQUEST", "invalid mail key request");
  for (const auto& id : ids)
    if (!id.is_string() || !token(id.get_ref<const std::string&>())) throw Error("BAD_REQUEST", "invalid X-MSG-ID");

  if (reply && target == id_.serial_no()) {
    auto payload = wire::open({wire::Kind::sealed, b64_decode(p.at("keys"))}, id_.enc_secret);
    if (!payload) throw Error("BAD_BUNDLE", "no key slot for requester");
    auto keys = json::parse(payload->begin(), payload->end());
    if (!keys.is_array() || keys.size() != ids.size()) throw Error("BAD_BUNDLE", "incomplete key bundle");
    for (size_t i = 0; i < ids.size(); ++i) recover_mail(ids[i], keys[i]);
  }
  // An answer can arrive before the request. Keep its signed coverage, not just a batch-local flag.
  if (target != id_.serial_no())
    for (const auto& id : ids)
      db_.q("INSERT INTO key_requests(target,request,msgid,answered) VALUES(?,?,?,?) ON CONFLICT(target,request,msgid) "
            "DO UPDATE SET answered=MAX(answered,excluded.answered)", {target, request, id, reply ? 1 : 0});
  return "stored";
}

void Engine::recover_mail(const std::string& id, const json& keys) {
  auto rows = db_.q("SELECT raw FROM locked_mail WHERE msgid=?", {id});
  if (rows.empty()) return;
  Bytes cek = b64_decode(keys.at("cek"));
  auto m = wire::unpack_message(wire::open_with_key(wire::read_mail(rows[0]["raw"]), cek));
  if (m.type() != proto::kMailChunk && m.type() != proto::kEnvelopeCode)
    throw Error("BAD_BUNDLE", "not a diary mail");
  const auto origin = device(m.get("SERIAL-NO"));
  if (m.type() == proto::kEnvelopeCode && keys.contains("dek") && origin && origin->trust == "trusted" &&
      proto::verify_signature(m, origin->dev_pub)) {
    Bytes dek = b64_decode(keys.at("dek"));
    proto::open_envelope_meta(m, dek);  // authenticate before retaining a supplied DEK
    db_.q("INSERT OR IGNORE INTO deks(origin,corr_id,dairy_id,rev,dek_enc) VALUES(?,?,?,?,?)",
          {m.get("SERIAL-NO"), m.get("CORR-ID"), m.get("ID"), std::stoll(m.get("REV")), local_seal({{"dek", keys.at("dek")}})});
    secure_zero(dek);
  }
  const auto status = ingest(proto::to_rfc822(m));  // normal signature, trust and chunk checks still apply
  if (status == "corrupt") throw Error("BAD_BUNDLE", "invalid recovered diary mail");
  cache_note_key(id, m, cek);
  secure_zero(cek);
  db_.q("DELETE FROM locked_mail WHERE msgid=?", {id});
}

int64_t Engine::process_mail_keys(bool retry) {
  const auto me = id_.serial_no();
  std::string peers;
  for (const auto& r : db_.q("SELECT serial_no FROM devices WHERE trust='trusted' AND serial_no<>? ORDER BY serial_no", {me}))
    peers += r["serial_no"].get<std::string>();
  if (peers.empty()) return 0;
  Tx tx(db_);
  if (retry) db_.q("UPDATE locked_mail SET peers=''");
  int64_t requested = 0;
  for (;;) {
    json ids = json::array();
    for (const auto& r : db_.q("SELECT msgid FROM locked_mail WHERE peers<>? LIMIT ?", {peers, batch_size})) {
      ids.push_back(r["msgid"]);
      db_.q("UPDATE locked_mail SET peers=? WHERE msgid=?", {peers, r["msgid"]});
    }
    if (ids.empty()) break;
    requested += static_cast<int64_t>(ids.size());
    auto m = new_message("key_req");
    proto::plain_payload(m, {{"request", random_hex(16)}, {"target", me}, {"ids", ids}});
    enqueue(m, "", "");
  }
  for (const auto& group : db_.q("SELECT DISTINCT r.target,r.request,d.enc_pub FROM key_requests r JOIN devices d "
                                 "ON d.serial_no=r.target WHERE answered=0 AND d.trust='trusted'")) {
    json ids = json::array(), keys = json::array();
    for (const auto& r : db_.q("SELECT k.msgid,k.key_enc,k.is_envelope,d.dek_enc FROM key_requests r JOIN mail_keys k "
                               "ON k.msgid=r.msgid LEFT JOIN deks d ON d.origin=k.origin AND d.corr_id=k.corr_id "
                               "WHERE r.target=? AND r.request=? AND r.answered=0 LIMIT ?", {group["target"], group["request"], batch_size})) {
      json item = {{"cek", local_open(r["key_enc"])}};
      if (r["is_envelope"] == 1 && !r["dek_enc"].is_null()) item["dek"] = local_open(r["dek_enc"])["dek"];
      ids.push_back(r["msgid"]);
      keys.push_back(std::move(item));
      db_.q("UPDATE key_requests SET answered=1 WHERE target=? AND msgid=? AND answered=0", {group["target"], r["msgid"]});
    }
    if (ids.empty()) continue;
    // Peers can see coverage inside the outer sealed mail, but only the requester can open the keys.
    auto packet = wire::seal(to_bytes(keys.dump()), {b64_decode(group["enc_pub"])});
    auto m = new_message("key_bundle");
    proto::plain_payload(m, {{"request", group["request"]}, {"target", group["target"]}, {"ids", ids}, {"keys", b64_encode(packet.body)}});
    enqueue(m, "", group["target"]);
  }
  tx.commit();
  return requested;
}
}  // namespace od
