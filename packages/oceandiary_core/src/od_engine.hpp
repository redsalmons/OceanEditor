#pragma once
#include <map>
#include <memory>
#include <mutex>
#include <set>

#include "od_common.hpp"
#include "od_db.hpp"
#include "od_identity.hpp"
#include "od_protocol.hpp"
#include "od_wire.hpp"

namespace od {

// Result of submitting queued mails in order over one session. Submission stops at the first failure.
struct SendResult {
  size_t accepted = 0;   // leading mails the server accepted
  std::string error;     // "" | TEMPORARY | AUTH_FAILED | TLS_FAILED | REJECTED | TOO_LARGE | QUOTA
  std::string message;   // server reply text or transport error
};

struct FetchedMail {
  std::string ref;  // transport-specific handle (e.g. IMAP UID) used to mark the mail processed
  std::string raw;
};

struct FetchResult {
  std::vector<FetchedMail> mails;
  // Self-sent mails recognised by their X-MSG-ID token in the headers peek; bodies are never fetched.
  std::vector<std::pair<std::string, std::string>> self;  // (ref, X-MSG-ID)
  int64_t junk_count = 0;              // sync mails found (not fetched) in the junk folder
  std::vector<std::string> junk_ids;   // their X-DAIRY-ID values
  int64_t inbox_all = 0;               // diagnostics: new mails in the fetched UID range
  int64_t inbox_proto = 0;             // diagnostics: of those, how many carry X-DAIRY-VERSION
  std::map<std::string, int64_t> folder_scan;  // diagnostics: protocol candidates per non-INBOX folder
  std::string peek_sample;             // diagnostics: raw UID FETCH response sample for parser validation
};

class Transport {
 public:
  virtual ~Transport() = default;
  // Stable identity of the mailbox; the fetch cursor is kept per id.
  virtual std::string id() const = 0;
  // Network mail uses the outer protocol; in-process core tests can transport logical messages directly.
  virtual std::string wire_address() const { return {}; }
  virtual SendResult send_batch(const std::vector<std::string>& raws) = 0;
  // Returns mails newer than `cursor` (opaque, transport-defined) and advances it.
  // Mails whose Message-ID is in `self_ids` are confirmed as delivered without fetching bodies.
  virtual FetchResult fetch_new(std::string& cursor, const std::set<std::string>& self_ids) = 0;
  // Called with refs of mails that were processed successfully (IMAP: mark \Seen).
  virtual void mark_processed(const std::vector<std::string>&) {}
  // Called with refs of mails that could not be processed; they must stay unread.
  virtual void mark_failed(const std::vector<std::string>&) {}
};

// In-process mailbox shared by name (tests / demos).
class MemoryMailbox : public Transport {
 public:
  explicit MemoryMailbox(const std::string& name);
  std::string id() const override { return "memory:" + name_; }
  SendResult send_batch(const std::vector<std::string>& raws) override;
  FetchResult fetch_new(std::string& cursor, const std::set<std::string>& self_ids) override;
  void send(const std::string& raw);
  // Test hook: swap two stored mails to simulate out-of-order delivery.
  void swap_messages(size_t a, size_t b);
  // Test hook: remove every stored mail from the mailbox (slots stay, so index cursors remain valid).
  void expunge_all();
  size_t size() const;
  static void clear_all();

 private:
  struct State {
    std::mutex mu;
    std::vector<std::string> mails;
  };
  std::string name_;
  std::shared_ptr<State> state_;
};

struct EngineOptions {
  size_t batch_count = 50;                 // mails per SMTP session
  size_t batch_bytes = 30 * 1024 * 1024;   // bytes per SMTP session
  int tombstone_retain_days = 30;
  std::string mail_address = "device@oceandiary.local";
  std::string mailbox_address = "sync@oceandiary.local";
  std::string db_key;  // 64 hex chars: SQLCipher raw key for whole-database encryption; empty = unencrypted (tests)
  Bytes license_pub;  // license verify key override (tests); empty = compiled-in public key
};

class Engine {
 public:
  Engine(const std::string& db_path, Identity identity, EngineOptions options = {});
  void set_transport(std::shared_ptr<Transport> t);
  // Deletes mailbox-scoped sync state (send queue, inbox scan state, in-flight protocol tables).
  // Identity data — notes, deks, envelopes, devices, pairings, merged revisions — is kept.
  void purge_mail_state();
  const Identity& identity() const { return id_; }

  // Notes (working copy; protocol revisions are produced by commit()).
  json note_create(const json& args);
  json note_update(const std::string& dairy_id, const json& patch);
  json note_delete(const std::string& dairy_id);
  json note_restore(const std::string& dairy_id);
  json note_purge(const std::string& dairy_id);
  json note_get(const std::string& dairy_id);
  json note_list(const json& opts);
  json note_versions(const std::string& dairy_id);
  json note_resolve(const std::string& dairy_id, const json& merged);
  json note_links(const std::string& dairy_id);
  json note_backlinks(const std::string& dairy_id);
  json note_graph();

  // Sync.
  json commit();
  json push();
  json pull();
  json sync();
  void announce();
  json request_history();
  std::string ingest(const std::string& raw);
  std::string ingest_pairing(const wire::Packet& packet);
  // License. Sync transport (od_use_mail_transport) is Pro-only; everything else stays free.
  // Stored license: {"product":"pro","id":"..","emails":[sync addresses],"issued":..,"code":"ODL1..."}.
  json license_status();                          // {"pro":false} or the stored record
  json license_apply(const std::string& code);    // verifies + stores a signed ODL1 code
  void license_check_mail(const std::string& address);  // PRO_REQUIRED / LICENSE_EMAIL gate for mail accounts

  // 
  // Devices.
  json devices();
  void device_approve(const std::string& serial_no);
  void device_revoke(const std::string& serial_no);
  json status();
  // Clears retry back-off and any auth/TLS pause so the queue is retried on the next flush.
  void retry_now();

 private:
  struct Dev {
    std::string serial_no, account_id, device_name, cert_fp, trust;
    Bytes dev_cert, ca_cert, enc_pub, dev_pub;
  };

  // storage helpers
  std::string local_seal(const json& j);
  json local_open(const std::string& s);
  void set_note_meta_cols(const std::string& dairy_id, const json& c);
  std::string meta_get(const std::string& k, const std::string& def = "");
  void meta_set(const std::string& k, const std::string& v);
  void create_schema();

  // devices / trust
  std::optional<Dev> device(const std::string& serial);
  void upsert_device(const proto::DeviceRecord& r, const std::string& trust);
  bool reevaluate_trust();
  void retry_pending();
  void confirm_pair(const std::string& fp);
  void bind_pair(const std::string& fp, const proto::DeviceRecord& rec);
  void exclude_peer(const std::string& serial, const std::string& fp);
  bool revoked_binding(const std::string& serial, const std::string& fp);
  std::string accept_revocation(const proto::Message& m);
  void queue_pair_packet(const wire::Packet& packet, const std::string& target = "");
  std::string accept_pair_identity(const proto::Message& m);
  std::string ingest_approval(const wire::Packet& packet);
  std::string outgoing_wire(const json& row, std::string& receipt, std::string& msgid);
  std::string receive_wire(const std::string& raw);
  std::string last_corrupt_reason_;  // last receive_wire failure detail, surfaced in pull() stats
  void cache_note_key(const std::string& id, const proto::Message& m, const Bytes& key);
  int64_t process_mail_keys(bool retry = false);
  int64_t request_missing_deks();
  std::string handle_key_mail(const proto::Message& m);
  void recover_mail(const std::string& msgid, const json& keys);
  bool uses_wire() const { return transport_ && !transport_->wire_address().empty(); }

  // outgoing
  proto::Message new_message(const std::string& type, const std::string& dairy_id = "", int64_t rev = 0, const std::string& corr = "");
  void enqueue(proto::Message& m, const std::string& dairy_id, const std::string& corr);
  void queue_mail(const proto::Message& m, const std::string& dairy_id, const std::string& corr);
  void commit_note(const json& note_row);
  void process_late_join();
  void resend_history(const std::string& target_serial);
  json flush_outbox();
  void record_send_error(const json& row, const SendResult& r);

  // incoming
  std::string handle(const proto::Message& m, const std::string& raw);
  std::string handle_announce(const proto::Message& m, const std::string& raw);
  std::string handle_mail_chunk(const proto::Message& m);
  std::string handle_envelope(const proto::Message& m);
  std::string handle_late_join(const proto::Message& m);
  void apply_entries(const std::string& wrapper, const std::string& origin, const std::string& corr,
                     const std::string& dairy_id, int64_t rev, const json& entries);
  void store_envelope_code(const std::string& origin, const std::string& corr, const std::string& dairy_id, int64_t rev,
                           const std::string& message_id, const std::map<std::string, std::string>& hdr, const json& shell);
  void try_assemble(const std::string& origin, const std::string& corr);
  void assemble_revision(const json& row, const Bytes& dek);
  void mark_corrupt(const json& row, const std::string& reason);
  void refresh_note(const std::string& dairy_id);
  std::set<std::string> head_shas(const std::string& dairy_id);

  // views
  std::string decrypt_state(const std::string& dairy_id);
  std::string sync_state(const std::string& dairy_id, bool dirty);
  json note_json(const json& row, bool with_body);
  json placeholder_json(const std::string& dairy_id);
  std::string resolve_link(const std::string& target);
  std::vector<json> extract_links(const std::string& body);
  void rebuild_note_links(const std::string& dairy_id);
  void reresolve_link_dsts();
  void links_note_written(const std::string& dairy_id);
  void rebuild_all_note_links();
  json get_row(const std::string& dairy_id);

  Db db_;
  Identity id_;
  std::string pairing_fp_;
  EngineOptions opt_;
  std::shared_ptr<Transport> transport_;
  std::recursive_mutex mu_;
  std::recursive_mutex net_mu_;
};

}  // namespace od
