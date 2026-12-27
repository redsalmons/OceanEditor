#include "od_oauth.hpp"
#include "od_mail_tokens.hpp"
#include "od_proxy.hpp"

#include <algorithm>
#include <mutex>

#ifdef OD_HAVE_CURL
#include <curl/curl.h>
#endif

#if __has_include("od_oauth_config.h")
#include "od_oauth_config.h"
#endif

// Public client identifiers (not secrets): override from CMake with -DOD_GOOGLE_CLIENT_ID=... / -DOD_MS_CLIENT_ID=...
#ifndef OD_GOOGLE_CLIENT_ID
#define OD_GOOGLE_CLIENT_ID "your-google-client-id.apps.googleusercontent.com"
#endif
#ifndef OD_MS_CLIENT_ID
#define OD_MS_CLIENT_ID "your-microsoft-client-id"
#endif
// Google's Desktop-app client secret is designed to ship inside the client binary (it grants no
// extra trust on its own); the token endpoint still requires it on exchange and refresh.
#ifndef OD_GOOGLE_CLIENT_SECRET
#define OD_GOOGLE_CLIENT_SECRET "your-google-client-secret"
#endif

namespace od::mail {

namespace {

struct Endpoints {
  const char* authorize_url;
  const char* token_url;
  const char* scope;
  const char* redirect_uri;
  const char* client_id;
  const char* extra_auth;    // extra authorize-url query pairs (pre-encoded), may be empty
  const char* email_claim;    // id_token claim holding the mailbox address
  const char* refresh_scope;  // token-endpoint scope for the mail-reading token (Microsoft: one resource per token)
  const char* client_secret;  // sent on exchange/refresh when the provider requires it (Google)
};

struct OAuthProvider : Endpoints {
  explicit OAuthProvider(Endpoints e) : Endpoints(e) {}
  virtual ~OAuthProvider() = default;
  virtual json finish(json reply, const std::string&, const std::string&) const { return reply; }
};
struct MicrosoftProvider final : OAuthProvider {
  using OAuthProvider::OAuthProvider;
#ifdef OD_HAVE_CURL
  json finish(json reply, const std::string& refresh, const std::string& ca) const override;
#endif
};

const OAuthProvider& provider(const std::string& name) {
  static const OAuthProvider google({"https://accounts.google.com/o/oauth2/v2/auth", "https://oauth2.googleapis.com/token",
                                     "https://mail.google.com/ openid email", "http://localhost", OD_GOOGLE_CLIENT_ID,
                                     "access_type=offline&prompt=select_account%20consent", "email", "", OD_GOOGLE_CLIENT_SECRET});
  static const MicrosoftProvider microsoft({"https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
      "https://login.microsoftonline.com/common/oauth2/v2.0/token",
      "openid email profile offline_access https://outlook.office.com/IMAP.AccessAsUser.All https://graph.microsoft.com/Mail.Send",
      "http://localhost", OD_MS_CLIENT_ID, "", "preferred_username",
      "openid email profile offline_access https://outlook.office.com/IMAP.AccessAsUser.All", ""});
  if (name == "gmail") return google;
  if (name == "microsoft") return microsoft;
  throw Error("BAD_CONFIG", "unknown oauth provider: " + name);
}

// Email claim inside an id_token JWT payload. Claims are read without signature verification — the token
// arrives over TLS from the token endpoint itself.
std::string jwt_email(const std::string& id_token, const char* claim) {
  const size_t a = id_token.find('.');
  const size_t b = a == std::string::npos ? a : id_token.find('.', a + 1);
  if (a == std::string::npos || b == std::string::npos) return {};
  std::string seg = id_token.substr(a + 1, b - a - 1);
  for (char& c : seg) c = (c == '-' ? '+' : (c == '_' ? '/' : c));
  const json payload = json::parse(to_str(b64_decode(seg)), nullptr, false);
  if (payload.is_discarded()) return {};
  return payload.value(claim, std::string());
}

// Normalised token reply; exchange and refresh share the same shape.
json token_reply(const json& r, const OAuthProvider& p) {
  json out;
  out["access_token"] = r.at("access_token");
  if (r.contains("refresh_token")) out["refresh_token"] = r["refresh_token"];
  out["expires_in"] = r.value("expires_in", 3600);
  if (const std::string idt = r.value("id_token", std::string()); !idt.empty()) {
    if (const std::string em = jwt_email(idt, p.email_claim); !em.empty()) out["email"] = em;
  }
  return out;
}

}  // namespace

json oauth_config(const std::string& name) {
  const OAuthProvider& p = provider(name);
  return {{"authorize_url", p.authorize_url},
          {"scope", p.scope},
          {"redirect_uri", p.redirect_uri},
          {"client_id", p.client_id},
          {"extra_auth", p.extra_auth},
          {"email_claim", p.email_claim}};
}

json oauth_pkce() {
  const std::string verifier = b64url_encode(random_bytes(64));
  return {{"verifier", verifier}, {"challenge", b64url_encode(sha256(to_bytes(verifier)))}};
}

#ifdef OD_HAVE_CURL

namespace {

size_t on_write(char* data, size_t size, size_t n, void* user) {
  static_cast<std::string*>(user)->append(data, size * n);
  return size * n;
}

// application/x-www-form-urlencoded POST with each value url-encoded by libcurl.
std::string form_post(const std::string& url, const std::vector<std::pair<std::string, std::string>>& fields,
                      const std::string& ca_bundle) {
  static std::once_flag once;
  std::call_once(once, [] { curl_global_init(CURL_GLOBAL_DEFAULT); });
  CURL* h = curl_easy_init();
  if (!h) throw Error("TEMPORARY", "curl_easy_init failed");
  std::string form;
  for (const auto& [k, v] : fields) {
    char* esc = curl_easy_escape(h, v.c_str(), (int)v.size());
    form += (form.empty() ? "" : "&") + k + "=" + esc;
    curl_free(esc);
  }
  std::string body;
  curl_easy_setopt(h, CURLOPT_URL, url.c_str());
  if (const std::string px = system_proxy_for(url); !px.empty())
    curl_easy_setopt(h, CURLOPT_PROXY, px.c_str());
  curl_easy_setopt(h, CURLOPT_POSTFIELDS, form.c_str());
  curl_easy_setopt(h, CURLOPT_WRITEFUNCTION, on_write);
  curl_easy_setopt(h, CURLOPT_WRITEDATA, &body);
  curl_easy_setopt(h, CURLOPT_SSL_VERIFYPEER, 1L);
  curl_easy_setopt(h, CURLOPT_SSL_VERIFYHOST, 2L);
#ifdef _WIN32
  curl_easy_setopt(h, CURLOPT_SSL_OPTIONS, CURLSSLOPT_NATIVE_CA);
#else
  if (!ca_bundle.empty()) curl_easy_setopt(h, CURLOPT_CAINFO, ca_bundle.c_str());
#endif
  curl_easy_setopt(h, CURLOPT_TIMEOUT, 30L);
  curl_easy_setopt(h, CURLOPT_CONNECTTIMEOUT, 20L);
  curl_easy_setopt(h, CURLOPT_NOSIGNAL, 1L);
  char err[CURL_ERROR_SIZE] = {0};
  curl_easy_setopt(h, CURLOPT_ERRORBUFFER, err);
  const CURLcode rc = curl_easy_perform(h);
  long http = 0;
  curl_easy_getinfo(h, CURLINFO_RESPONSE_CODE, &http);
  curl_easy_cleanup(h);
  if (rc != CURLE_OK) throw Error("TEMPORARY", err[0] ? err : curl_easy_strerror(rc));
  const json r = json::parse(body, nullptr, false);
  if (r.is_discarded()) throw Error(http >= 500 ? "TEMPORARY" : "BAD_CONFIG", "token endpoint returned a non-JSON reply");
  if (r.contains("error")) {
    const std::string code = r.value("error", std::string());
    const std::string desc = r.value("error_description", code);
    // invalid_grant = revoked/expired credential → re-auth; everything else auth-shaped is still AUTH_FAILED.
    throw Error("AUTH_FAILED", desc);
  }
  if (http < 200 || http >= 300) throw Error("TEMPORARY", "token endpoint HTTP " + std::to_string(http));
  return body;
}

// Microsoft issues one token per resource: the reply already holds the IMAP token, and the (multi-resource)
// refresh token is redeemed once more for the Graph send token. The transport receives both as one credential,
// and the newest refresh token wins when Microsoft rotates it.
json MicrosoftProvider::finish(json out, const std::string& refresh_token, const std::string& ca_bundle) const {
  const json r = json::parse(form_post(token_url,
                                     {{"client_id", client_id},
                                      {"refresh_token", out.value("refresh_token", refresh_token)},
                                      {"grant_type", "refresh_token"},
                                      {"scope", "https://graph.microsoft.com/Mail.Send"}}, ca_bundle));
  std::string granted = r.value("scope", std::string());
  std::transform(granted.begin(), granted.end(), granted.begin(), [](unsigned char c) { return (char)std::tolower(c); });
  if (granted.find("mail.send") == std::string::npos) throw Error("AUTH_FAILED", "Mail.Send permission was not granted");
  if (r.contains("refresh_token")) out["refresh_token"] = r["refresh_token"];
  out["access_token"] = ResourceTokens{out.at("access_token"), r.at("access_token")}.encode();
  out["expires_in"] = std::min(out["expires_in"].get<int64_t>(), r.value("expires_in", (int64_t)3600));
  return out;
}

}  // namespace

json oauth_exchange(const json& args) {
  const OAuthProvider& p = provider(args.at("provider").get<std::string>());
  const std::string ca = args.value("caBundle", std::string());
  std::vector<std::pair<std::string, std::string>> form{{"client_id", p.client_id},
                                                        {"code", args.at("code").get<std::string>()},
                                                        {"redirect_uri", args.value("redirect_uri", std::string(p.redirect_uri))},
                                                        {"grant_type", "authorization_code"},
                                                        {"code_verifier", args.at("verifier").get<std::string>()}};
  if (*p.refresh_scope) form.push_back({"scope", p.refresh_scope});
  if (*p.client_secret) form.push_back({"client_secret", p.client_secret});
  return p.finish(token_reply(json::parse(form_post(p.token_url, form, ca)), p), "", ca);
}

json oauth_refresh(const json& args) {
  const OAuthProvider& p = provider(args.at("provider").get<std::string>());
  std::vector<std::pair<std::string, std::string>> form{{"client_id", p.client_id},
                                                        {"refresh_token", args.at("refresh_token").get<std::string>()},
                                                        {"grant_type", "refresh_token"}};
  if (*p.refresh_scope) form.push_back({"scope", p.refresh_scope});
  if (*p.client_secret) form.push_back({"client_secret", p.client_secret});
  const std::string ca = args.value("caBundle", std::string());
  return p.finish(token_reply(json::parse(form_post(p.token_url, form, ca)), p),
                         args.at("refresh_token").get<std::string>(), ca);
}

#else  // !OD_HAVE_CURL

json oauth_exchange(const json&) { throw Error("UNSUPPORTED", "mail transport is not available on this platform yet"); }
json oauth_refresh(const json&) { throw Error("UNSUPPORTED", "mail transport is not available on this platform yet"); }

#endif

}  // namespace od::mail
