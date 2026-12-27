#pragma once
#include "od_common.hpp"

struct sqlite3;

namespace od {

// Minimal SQLite (SQLCipher) wrapper. Parameters: JSON integers / strings / null. Rows come back as JSON objects.
// Binary data is stored as base64 text by the callers.
// key_hex: 64 hex chars (32-byte raw key) enables whole-database encryption; empty opens unencrypted.
// An existing plaintext database is migrated in place to the encrypted format on first keyed open.
class Db {
 public:
  explicit Db(const std::string& path, const std::string& key_hex = "");
  ~Db();
  Db(const Db&) = delete;
  Db& operator=(const Db&) = delete;

  std::vector<json> q(const std::string& sql, const std::vector<json>& params = {});
  void exec(const std::string& sql);

 private:
  sqlite3* db_ = nullptr;
};

class Tx {
 public:
  explicit Tx(Db& db) : db_(db) { db_.exec("BEGIN IMMEDIATE"); }
  ~Tx() {
    if (!done_) db_.exec("ROLLBACK");
  }
  void commit() {
    db_.exec("COMMIT");
    done_ = true;
  }

 private:
  Db& db_;
  bool done_ = false;
};

}  // namespace od
