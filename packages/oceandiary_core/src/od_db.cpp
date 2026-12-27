#include "od_db.hpp"

#include <cstdio>

#ifndef SQLITE_HAS_CODEC
#define SQLITE_HAS_CODEC 1  // SQLCipher: exposes sqlite3_key
#endif
#include "third_party/sqlite/sqlite3.h"

namespace od {

namespace {
[[noreturn]] void fail(sqlite3* db, const char* what) { throw Error("DB_ERROR", std::string(what) + ": " + sqlite3_errmsg(db)); }
}  // namespace

namespace {
constexpr int kOpenFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;

bool readable(sqlite3* db) { return sqlite3_exec(db, "SELECT count(*) FROM sqlite_master", nullptr, nullptr, nullptr) == SQLITE_OK; }

void remove_db_files(const std::string& path) {
  for (const char* suffix : {"", "-wal", "-shm"}) std::remove((path + suffix).c_str());
}

// Re-encrypts a plaintext database: export into a keyed sibling file, then swap it in.
void migrate_plaintext(const std::string& path, const std::string& key_hex) {
  sqlite3* plain = nullptr;
  if (sqlite3_open_v2(path.c_str(), &plain, kOpenFlags, nullptr) != SQLITE_OK) fail(plain, "open plaintext database");
  const std::string tmp = path + ".enc-migrating";
  remove_db_files(tmp);
  const std::string sql = "PRAGMA wal_checkpoint(TRUNCATE);"
                          "ATTACH DATABASE '" + tmp + "' AS enc KEY \"x'" + key_hex + "'\";"
                          "SELECT sqlcipher_export('enc');"
                          "DETACH DATABASE enc;";
  char* err = nullptr;
  if (sqlite3_exec(plain, sql.c_str(), nullptr, nullptr, &err) != SQLITE_OK) {
    std::string m = err ? err : "unknown";
    sqlite3_free(err);
    sqlite3_close(plain);
    remove_db_files(tmp);
    throw Error("DB_ERROR", "encrypt existing database: " + m);
  }
  sqlite3_close(plain);
  remove_db_files(path);
  if (std::rename(tmp.c_str(), path.c_str()) != 0) throw Error("DB_ERROR", "replace database with encrypted copy");
}
}  // namespace

Db::Db(const std::string& path, const std::string& key_hex) {
  if (!key_hex.empty() && key_hex.size() != 64) throw Error("BAD_ARGS", "db_key must be 64 hex characters");
  auto open_keyed = [&] {
    if (sqlite3_open_v2(path.c_str(), &db_, kOpenFlags, nullptr) != SQLITE_OK) fail(db_, "open database");
    if (!key_hex.empty()) {
      const std::string k = "x'" + key_hex + "'";
      if (sqlite3_key(db_, k.data(), (int)k.size()) != SQLITE_OK) fail(db_, "set database key");
    }
  };
  open_keyed();
  if (!key_hex.empty() && !readable(db_)) {
    // Either a wrong key, or a database created before encryption was enabled.
    sqlite3_close(db_);
    db_ = nullptr;
    sqlite3* probe = nullptr;
    const bool plain = sqlite3_open_v2(path.c_str(), &probe, SQLITE_OPEN_READONLY, nullptr) == SQLITE_OK && readable(probe);
    sqlite3_close(probe);
    if (!plain) throw Error("DB_KEY", "database key does not match");
    migrate_plaintext(path, key_hex);
    open_keyed();
    if (!readable(db_)) fail(db_, "open encrypted database");
  }
  sqlite3_busy_timeout(db_, 5000);
  exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;");
}

Db::~Db() { sqlite3_close(db_); }

void Db::exec(const std::string& sql) {
  char* err = nullptr;
  if (sqlite3_exec(db_, sql.c_str(), nullptr, nullptr, &err) != SQLITE_OK) {
    std::string m = err ? err : "unknown";
    sqlite3_free(err);
    throw Error("DB_ERROR", m);
  }
}

std::vector<json> Db::q(const std::string& sql, const std::vector<json>& params) {
  sqlite3_stmt* st = nullptr;
  if (sqlite3_prepare_v2(db_, sql.c_str(), -1, &st, nullptr) != SQLITE_OK) fail(db_, "prepare");
  for (size_t i = 0; i < params.size(); ++i) {
    const json& p = params[i];
    int idx = (int)i + 1;
    if (p.is_null()) sqlite3_bind_null(st, idx);
    else if (p.is_number_integer()) sqlite3_bind_int64(st, idx, p.get<int64_t>());
    else if (p.is_string()) {
      const std::string& s = p.get_ref<const std::string&>();
      sqlite3_bind_text(st, idx, s.c_str(), (int)s.size(), SQLITE_TRANSIENT);
    } else {
      sqlite3_finalize(st);
      throw Error("DB_ERROR", "unsupported parameter type");
    }
  }
  std::vector<json> rows;
  int rc;
  while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
    json row = json::object();
    for (int c = 0; c < sqlite3_column_count(st); ++c) {
      const char* name = sqlite3_column_name(st, c);
      switch (sqlite3_column_type(st, c)) {
        case SQLITE_INTEGER: row[name] = (int64_t)sqlite3_column_int64(st, c); break;
        case SQLITE_TEXT: row[name] = std::string((const char*)sqlite3_column_text(st, c), sqlite3_column_bytes(st, c)); break;
        default: row[name] = nullptr;
      }
    }
    rows.push_back(std::move(row));
  }
  if (rc != SQLITE_DONE) {
    sqlite3_finalize(st);
    fail(db_, "step");
  }
  sqlite3_finalize(st);
  return rows;
}

}  // namespace od
