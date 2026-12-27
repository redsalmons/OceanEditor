// Forwarder for the bundled SQLite amalgamation (third-party code: warnings silenced).
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#include "../../src/third_party/sqlite/sqlite3.c"
#pragma clang diagnostic pop
