#include "ocean_core.h"

#include <cstdlib>
#include <cstring>

#include "od_engine.hpp"
#include "od_mail.hpp"
#include "od_oauth.hpp"

struct od_core {
  std::unique_ptr<od::Engine> engine;
};

namespace {
char* dup(const std::string& s) {
  char* p = (char*)std::malloc(s.size() + 1);
  std::memcpy(p, s.c_str(), s.size() + 1);
  return p;
}

std::string error_doc(const std::string& code, const std::string& message) {
  return od::json{{"error", {{"code", code}, {"message", message}}}}.dump();
}

template <typename F>
char* call(F&& f) {
  try {
    return dup(od::json{{"ok", f()}}.dump());
  } catch (const od::Error& e) {
    return dup(error_doc(e.code, e.what()));
  } catch (const od::json::exception& e) {
    return dup(error_doc("BAD_JSON", e.what()));
  } catch (const std::exception& e) {
    return dup(error_doc("INTERNAL", e.what()));
  }
}

od::json parse_args(const char* s) { return s && *s ? od::json::parse(s) : od::json::object(); }
}  // namespace

extern "C" {

void od_free(char* s) { std::free(s); }

char* od_version(void) { return dup("0.1.0"); }

char* od_identity_generate(const char* account_id, const char* device_name) {
  return call([&] {
    od::Identity id = od::Identity::generate(account_id, device_name);
    return od::json{{"secret_blob", od::b64_encode(id.to_secret_blob())}, {"serial_no", id.serial_no()}, {"cert_fp", id.cert_fp()}};
  });
}

od_core* od_open(const char* db_path, const char* secret_blob_b64, const char* options_json, char** error_json) {
  try {
    od::Identity id = od::Identity::from_secret_blob(od::b64_decode(secret_blob_b64));
    od::EngineOptions o;
    od::json opts = parse_args(options_json);
    o.tombstone_retain_days = opts.value("tombstone_retain_days", o.tombstone_retain_days);
    o.mail_address = opts.value("mail_address", o.mail_address);
    o.mailbox_address = opts.value("mailbox_address", o.mailbox_address);
    o.db_key = opts.value("db_key", o.db_key);
    const std::string lp = opts.value("license_pub", std::string());
    if (!lp.empty()) o.license_pub = od::b64_decode(lp);  // test builds inject their own verify key
    auto* c = new od_core{std::make_unique<od::Engine>(db_path, std::move(id), o)};
    return c;
  } catch (const od::Error& e) {
    if (error_json) *error_json = dup(error_doc(e.code, e.what()));
  } catch (const std::exception& e) {
    if (error_json) *error_json = dup(error_doc("OPEN_FAILED", e.what()));
  }
  return nullptr;
}

void od_close(od_core* core) { delete core; }

char* od_use_memory_transport(od_core* c, const char* name) {
  return call([&] {
    c->engine->set_transport(std::make_shared<od::MemoryMailbox>(name));
    return od::json(true);
  });
}

char* od_use_mail_transport(od_core* c, const char* config, const char* secret) {
  return call([&] {
    const od::json j = parse_args(config);
    c->engine->license_check_mail(j.value("address", j.value("username", std::string())));
    c->engine->set_transport(od::mail::make_transport(j, secret ? secret : ""));
    return od::json(true);
  });
}

char* od_license_status(od_core* c) { return call([&] { return c->engine->license_status(); }); }
char* od_license_apply(od_core* c, const char* code) { return call([&] { return c->engine->license_apply(code ? code : ""); }); }

char* od_purge_mail_state(od_core* c) {
  return call([&] {
    c->engine->purge_mail_state();
    return od::json(true);
  });
}

char* od_clear_transport(od_core* c) {
  return call([&] {
    c->engine->set_transport(nullptr);
    return od::json(true);
  });
}

char* od_mail_test(const char* config, const char* secret) {
  return call([&] { return od::mail::test_account(parse_args(config), secret ? secret : ""); });
}

char* od_retry_now(od_core* c) {
  return call([&] {
    c->engine->retry_now();
    return od::json(true);
  });
}

char* od_oauth_config(const char* provider) {
  return call([&] { return od::mail::oauth_config(provider ? provider : ""); });
}

char* od_oauth_pkce(void) { return call([] { return od::mail::oauth_pkce(); }); }

char* od_oauth_exchange(const char* a) { return call([&] { return od::mail::oauth_exchange(parse_args(a)); }); }

char* od_oauth_refresh(const char* a) { return call([&] { return od::mail::oauth_refresh(parse_args(a)); }); }

char* od_note_create(od_core* c, const char* a) { return call([&] { return c->engine->note_create(parse_args(a)); }); }
char* od_note_update(od_core* c, const char* id, const char* p) { return call([&] { return c->engine->note_update(id, parse_args(p)); }); }
char* od_note_delete(od_core* c, const char* id) { return call([&] { return c->engine->note_delete(id); }); }
char* od_note_restore(od_core* c, const char* id) { return call([&] { return c->engine->note_restore(id); }); }
char* od_note_purge(od_core* c, const char* id) { return call([&] { return c->engine->note_purge(id); }); }
char* od_note_links(od_core* c, const char* id) { return call([&] { return c->engine->note_links(id); }); }
char* od_note_backlinks(od_core* c, const char* id) { return call([&] { return c->engine->note_backlinks(id); }); }
char* od_note_graph(od_core* c) { return call([&] { return c->engine->note_graph(); }); }
char* od_note_get(od_core* c, const char* id) { return call([&] { return c->engine->note_get(id); }); }
char* od_note_list(od_core* c, const char* o) { return call([&] { return c->engine->note_list(parse_args(o)); }); }
char* od_note_versions(od_core* c, const char* id) { return call([&] { return c->engine->note_versions(id); }); }
char* od_note_resolve(od_core* c, const char* id, const char* m) { return call([&] { return c->engine->note_resolve(id, parse_args(m)); }); }

char* od_commit(od_core* c) { return call([&] { return c->engine->commit(); }); }
char* od_push(od_core* c) { return call([&] { return c->engine->push(); }); }
char* od_pull(od_core* c) { return call([&] { return c->engine->pull(); }); }
char* od_sync(od_core* c) { return call([&] { return c->engine->sync(); }); }
char* od_announce(od_core* c) {
  return call([&] {
    c->engine->announce();
    return od::json(true);
  });
}
char* od_request_history(od_core* c) { return call([&] { return c->engine->request_history(); }); }

char* od_devices(od_core* c) { return call([&] { return c->engine->devices(); }); }
char* od_device_approve(od_core* c, const char* s) {
  return call([&] {
    c->engine->device_approve(s);
    return od::json(true);
  });
}
char* od_device_revoke(od_core* c, const char* s) {
  return call([&] {
    c->engine->device_revoke(s);
    return od::json(true);
  });
}
char* od_status(od_core* c) { return call([&] { return c->engine->status(); }); }

}  // extern "C"
