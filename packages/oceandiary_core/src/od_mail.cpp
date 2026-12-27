#include "od_mail_curl.hpp"
namespace od::mail {
Config Config::parse(const json& j) {
  Config c;
  auto endpoint = [](const json& e, int def_port) {
    Endpoint p;
    p.host = e.at("host");
    p.security = e.value("security", std::string("ssl"));
    p.port = e.value("port", def_port);
    if (p.security != "ssl" && p.security != "starttls" && p.security != "plain")
      throw Error("BAD_CONFIG", "security must be ssl, starttls or plain");
    return p;
  };
  c.receive = j.value("receive", std::string("imap"));
  if (c.receive != "imap") throw Error("BAD_CONFIG", "unknown receive protocol");
  c.send = j.value("send", std::string("smtp"));
  if (c.send != "smtp" && c.send != "graph" && c.send != "imap-append")
    throw Error("BAD_CONFIG", "send must be smtp, graph or imap-append");
  if (c.send == "smtp") c.smtp = endpoint(j.at("smtp"), j.at("smtp").value("security", std::string("ssl")) == "ssl" ? 465 : 587);
  c.imap = endpoint(j.at("imap"), j.at("imap").value("security", std::string("ssl")) == "ssl" ? 993 : 143);
  c.username = j.at("username");
  c.address = j.value("address", c.username);
  c.auth = j.value("auth", std::string("password"));
  if (c.auth != "password" && c.auth != "xoauth2") throw Error("BAD_CONFIG", "auth must be password or xoauth2");
  if (c.send == "graph" && c.auth != "xoauth2") throw Error("BAD_CONFIG", "graph send requires auth xoauth2");
  c.folder = j.value("folder", std::string("INBOX"));
  if (c.folder.empty()) throw Error("BAD_CONFIG", "folder must not be empty");
  c.ca_bundle = j.value("caBundle", std::string());
  c.allow_insecure = j.value("allow_insecure", false);
  c.timeout = j.value("timeout", 60L);
  if (c.address.empty() || c.address.find('@') == std::string::npos) throw Error("BAD_CONFIG", "address must be an e-mail address");
  return c;
}

json CompositeTransport::test() {
  auto probe = [](auto& side) -> json {
    try { return side.test(); }
    catch (const Error& e) { return {{"error", {{"code", e.code}, {"message", e.what()}}}}; }
  };
  return {{"send", probe(*sender_)}, {"receive", probe(*receiver_)}};
}
#ifndef OD_HAVE_CURL

bool available() { return false; }
std::shared_ptr<Transport> make_transport(const json&, const std::string&) {
  throw Error("UNSUPPORTED", "mail transport is not available on this platform yet");
}
json test_account(const json&, const std::string&) { throw Error("UNSUPPORTED", "mail transport is not available on this platform yet"); }

#else
namespace {
std::shared_ptr<CompositeTransport> compose(const json& config, const std::string& secret) {
  const Config c = Config::parse(config);
  auto auth = make_authenticator(c, secret);
  return std::make_shared<CompositeTransport>(c.address, make_receiver(c, auth), make_sender(c, auth));
}
}  // namespace
bool available() { return true; }

std::shared_ptr<Transport> make_transport(const json& config, const std::string& secret) {
  return compose(config, secret);
}

json test_account(const json& config, const std::string& secret) {
  const Config c = Config::parse(config);
  auto auth = make_authenticator(c, secret);
  // IMAP APPEND rides the reader's login, so one session validates both directions — extra
  // probe logins trip providers that cap concurrent/repeated logins (sina drops the session).
  if (c.send == "imap-append") {
    try {
      const json r = make_receiver(c, auth)->test();
      return {{"send", {{"ok", true}, {"via", "imap-append"}}}, {"receive", r}};
    } catch (const Error& e) {
      const json err = {{"code", e.code}, {"message", e.what()}};
      return {{"send", {{"error", err}}}, {"receive", {"error", err}}};
    }
  }
  return std::make_shared<CompositeTransport>(c.address, make_receiver(c, auth), make_sender(c, auth))->test();
}

#endif

}  // namespace od::mail
