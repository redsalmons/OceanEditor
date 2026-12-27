#pragma once
#include <string>

#include "od_common.hpp"

namespace od::mail {

// OAuth2 helpers for mail account authorization (see OceanDiary_邮箱OAuth2认证设计文档).
// All provider constants (endpoints / scope / client_id / redirect_uri) live here; the UI only renders a WebView
// and passes back the intercepted code. Tokens travel as JSON; the kernel never persists them.

// Provider constants for the UI: {"authorize_url","scope","redirect_uri","client_id","extra_auth","email_claim"}.
// provider is "gmail" or "microsoft".
json oauth_config(const std::string& provider);

// PKCE pair (RFC 7636, S256): {"verifier","challenge"}.
json oauth_pkce();

// args: {"provider","code","verifier","caBundle"?} — POSTs grant_type=authorization_code to the token endpoint and
// normalises the reply to {"access_token","refresh_token","expires_in","email"}. access_token is the transport
// credential: a bearer for providers whose token both reads and sends (Gmail), and {"mail_read","mail_send"} JSON for Microsoft,
// where IMAP and Graph Mail.Send need separate tokens.
json oauth_exchange(const json& args);

// args: {"provider","refresh_token","caBundle"?} — POSTs grant_type=refresh_token; returns the same shape
// (refresh_token may rotate and must replace the stored one when present).
json oauth_refresh(const json& args);

}  // namespace od::mail
