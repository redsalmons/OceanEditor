/*
 * OceanDiary core C API.
 *
 * Every function that returns `char*` returns a heap-allocated UTF-8 JSON document that the caller must release
 * with od_free(). The document is either
 *     {"ok": <value>}                                   on success, or
 *     {"error": {"code": "<CODE>", "message": "..."}}   on failure.
 * Handles are internally synchronised and may be used from any thread. Sync calls block the caller, so hosts
 * should run them off the UI thread.
 */
#ifndef OCEAN_CORE_H_
#define OCEAN_CORE_H_

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#if defined(OD_BUILDING_CORE) && defined(OD_SHARED)
#define OD_API __declspec(dllexport)
#else
#define OD_API
#endif
#else
#define OD_API __attribute__((visibility("default"))) __attribute__((used))
#endif

typedef struct od_core od_core;

OD_API void od_free(char* s);
OD_API char* od_version(void);

/* Identity. The returned secret blob (base64) holds private keys and the local data key. The host must keep it in
 * the platform secure store (Keychain / Keystore / DPAPI / libsecret) and pass it back to od_open(). */
OD_API char* od_identity_generate(const char* account_id, const char* device_name);

/* Opens (creating if needed) the database at db_path. options_json may be NULL or e.g.
 * {"chunk_size":262144,"mail_address":"me@example.com","mailbox_address":"sync@example.com","db_key":"<64 hex>"}.
 * db_key enables SQLCipher whole-database encryption (the host generates it once and keeps it in the platform
 * secure store); an existing plaintext database is encrypted in place. A wrong key fails with DB_KEY.
 * Returns NULL on failure and sets *error_json (release with od_free). */
OD_API od_core* od_open(const char* db_path, const char* secret_blob_b64, const char* options_json, char** error_json);
OD_API void od_close(od_core* core);

/* Transport. The in-process mailbox (shared by name) serves demos and tests. */
OD_API char* od_use_memory_transport(od_core* core, const char* mailbox_name);

/* Mail account: SMTP sends, IMAP reads the INBOX (mails are never moved or deleted). config_json:
 * {"smtp":{"host","port","security":"ssl|starttls"},"imap":{...},"username":"me@x","address":"me@x",
 *  "auth":"password|xoauth2","send":"smtp|graph"}; send "graph" (Microsoft Graph sendMail) omits "smtp".
 * secret is the password / app password / OAuth2 credential (od_oauth access_token); it is kept in memory only and
 * never written to disk or logs.
 * Returns UNSUPPORTED on platforms built without libcurl. */
OD_API char* od_use_mail_transport(od_core* core, const char* config_json, const char* secret);
/* Removes the current transport; sync then reports NO_TRANSPORT. */
OD_API char* od_clear_transport(od_core* core);
/* Deletes mailbox-scoped sync state (send queue, inbox scan state, in-flight protocol tables) after an
 * account is removed. Identity data — notes, keys, devices, merged revisions — is unaffected. */
OD_API char* od_purge_mail_state(od_core* core);
/* Checks sending (SMTP login or Graph grant) and IMAP without sending: {"send":{"ok":true,"via":"smtp|graph"}|{"error":..},
 * "receive":{"ok":true,"junk_folder":".."}|{..}}. */
OD_API char* od_mail_test(const char* config_json, const char* secret);
/* Clears send back-off and an auth/TLS pause so the queue is retried on the next sync. */
OD_API char* od_retry_now(od_core* core);

/* License: mail sync (od_use_mail_transport) is Pro-only.
 * od_license_status → {"pro":false} or {"pro":true,"product","id","emails":[<bound sync mailboxes>],"issued","code"}.
 * od_license_apply verifies a signed ODL1 code and stores it; errors: LICENSE_BAD, LICENSE_UNAVAILABLE.
 * A signed code binds specific mailboxes; configuring another address fails LICENSE_EMAIL. */
OD_API char* od_license_status(od_core* core);
OD_API char* od_license_apply(od_core* core, const char* code);

/* OAuth2 helpers for mail account authorization (provider is "gmail" or "microsoft").
 * od_oauth_config returns the provider constants for building the authorize URL;
 * od_oauth_pkce returns {"verifier","challenge"};
 * od_oauth_exchange(args_json={"provider","code","verifier","caBundle"?}) and
 * od_oauth_refresh(args_json={"provider","refresh_token","caBundle"?}) POST the token endpoint and return
 * {"access_token","refresh_token","expires_in","email"}.
 * Returns UNSUPPORTED on platforms built without libcurl. */
OD_API char* od_oauth_config(const char* provider);
OD_API char* od_oauth_pkce(void);
OD_API char* od_oauth_exchange(const char* args_json);
OD_API char* od_oauth_refresh(const char* args_json);

/* Notes. args / patch / opts are JSON object strings. */
OD_API char* od_note_create(od_core* core, const char* args_json);
OD_API char* od_note_update(od_core* core, const char* dairy_id, const char* patch_json);
OD_API char* od_note_delete(od_core* core, const char* dairy_id);
OD_API char* od_note_restore(od_core* core, const char* dairy_id);
OD_API char* od_note_purge(od_core* core, const char* dairy_id); /* permanently removes a note that is in the trash */
OD_API char* od_note_get(od_core* core, const char* dairy_id);
OD_API char* od_note_list(od_core* core, const char* opts_json);
OD_API char* od_note_versions(od_core* core, const char* dairy_id);
OD_API char* od_note_resolve(od_core* core, const char* dairy_id, const char* merged_json);
OD_API char* od_note_links(od_core* core, const char* dairy_id);
OD_API char* od_note_backlinks(od_core* core, const char* dairy_id);
OD_API char* od_note_graph(od_core* core);

/* Sync. */
OD_API char* od_commit(od_core* core);
OD_API char* od_push(od_core* core);
OD_API char* od_pull(od_core* core);
OD_API char* od_sync(od_core* core);
OD_API char* od_announce(od_core* core);
OD_API char* od_request_history(od_core* core);

/* Devices (serial_no = fingerprint of the device identity CA certificate) and status. */
OD_API char* od_devices(od_core* core);
OD_API char* od_device_approve(od_core* core, const char* serial_no);
OD_API char* od_device_revoke(od_core* core, const char* serial_no);
OD_API char* od_status(od_core* core);

#ifdef __cplusplus
}
#endif
#endif
