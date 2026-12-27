#!/usr/bin/env bash
# Runs the SMTP/IMAP integration test (packages/oceandiary_core/tests/mail_it.cpp) against a local GreenMail server.
# Needs Java 17+ and the core build in build/core (see README).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
version=2.1.15
jar="$root/build/greenmail-standalone-$version.jar"
if [ ! -f "$jar" ]; then
  mkdir -p "$root/build"
  curl -fsSL -o "$jar" "https://repo1.maven.org/maven2/com/icegreen/greenmail-standalone/$version/greenmail-standalone-$version.jar"
fi
cmake --build "$root/build/core" --target od_mail_it
java -Dgreenmail.setup.test.smtp -Dgreenmail.setup.test.imap -Dgreenmail.hostname=127.0.0.1 \
  -Dgreenmail.users=sync:secret@oceandiary.test -Dgreenmail.users.login=email -Dgreenmail.verbose=false \
  -jar "$jar" >"$root/build/greenmail.log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
for _ in $(seq 1 60); do
  nc -z 127.0.0.1 3143 2>/dev/null && nc -z 127.0.0.1 3025 2>/dev/null && break
  sleep 0.5
done
OD_IT_SMTP_PORT=3025 OD_IT_IMAP_PORT=3143 "$root/build/core/od_mail_it"
