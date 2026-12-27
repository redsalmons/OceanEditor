#!/usr/bin/env python3
"""Probe Outlook IMAP XOAUTH2 with the app's own OAuth flow; prints token claims.

  python3 tools/test_outlook_imap.py [login-user]

Mirrors od_oauth.cpp exactly: authorize with the full multi-resource scope, then
narrow to the Exchange (IMAP) scope at token exchange. Decodes the issued access
token's aud/scp claims and tries an XOAUTH2 login on outlook.office365.com:993.
Diagnostic harness only — not shipped.
"""
import base64
import hashlib
import http.server
import imaplib
import json
import os
import secrets
import ssl
import sys
import urllib.parse
import urllib.request
import webbrowser

CLIENT_ID = os.environ.get("OD_MS_CLIENT_ID", "your-microsoft-client-id")
AUTH_SCOPE = ("openid email profile offline_access "
              "https://outlook.office.com/IMAP.AccessAsUser.All "
              "https://graph.microsoft.com/Mail.Send")
EXCHANGE_SCOPE = ("openid email profile offline_access "
                  "https://outlook.office.com/IMAP.AccessAsUser.All")
AUTH_URL = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
TOKEN_URL = "https://login.microsoftonline.com/common/oauth2/v2.0/token"
IMAP_HOST = "outlook.office365.com"


def post(url, form):
    req = urllib.request.Request(url, data=urllib.parse.urlencode(form).encode(),
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        return json.loads(e.read())


def jwt_claims(token):
    """None for opaque (non-JWT) tokens — issued when no resource scope was granted."""
    parts = token.split(".")
    if len(parts) != 3:
        return None
    seg = parts[1]
    seg += "=" * (-len(seg) % 4)
    return json.loads(base64.urlsafe_b64decode(seg))


def authorize():
    """Loopback code flow identical to od_oauth.cpp's oauth_exchange."""
    verifier = secrets.token_urlsafe(64)[:128]
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(16)
    code_box = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            q = urllib.parse.urlparse(self.path).query
            code_box.update(urllib.parse.parse_qs(q))
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"You can close this tab.")

        def log_message(self, *_):
            pass

    srv = http.server.HTTPServer(("localhost", 0), Handler)
    redirect = f"http://localhost:{srv.server_address[1]}/"
    query = urllib.parse.urlencode({
        "client_id": CLIENT_ID, "redirect_uri": redirect, "response_type": "code",
        "scope": AUTH_SCOPE, "state": state, "code_challenge": challenge,
        "code_challenge_method": "S256"})
    print("Opening browser for Microsoft consent (waiting up to 3 minutes)...", flush=True)
    webbrowser.open(f"{AUTH_URL}?{query}")
    srv.timeout = 300
    srv.handle_request()
    srv.server_close()

    params = code_box
    if not params:
        sys.exit("No OAuth callback received.")
    if params.get("state", [""])[0] != state:
        sys.exit("state mismatch")
    if "error" in params:
        sys.exit(f"denied: {params['error'][0]} {params.get('error_description', [''])[0]}")
    # exchange: same fields as od_oauth.cpp, including the narrowed refresh_scope
    t = post(TOKEN_URL, {"client_id": CLIENT_ID, "grant_type": "authorization_code",
                         "code": params["code"][0], "redirect_uri": redirect,
                         "code_verifier": verifier, "scope": EXCHANGE_SCOPE})
    if "error" in t:
        sys.exit(f"token exchange: {t['error']} {t.get('error_description', '')}")
    return t


def imap_probe(user, token):
    auth = f"user={user}\x01auth=Bearer {token}\x01\x01"
    try:
        imap = imaplib.IMAP4_SSL(IMAP_HOST, 993, ssl_context=ssl.create_default_context())
    except OSError as exc:
        print(f"IMAP connect failed: {exc}")
        return
    try:
        imap.authenticate("XOAUTH2", lambda _: auth)
        print(f"IMAP XOAUTH2 as {user}: SUCCESS")
    except imaplib.IMAP4.error as exc:
        print(f"IMAP XOAUTH2 as {user}: {exc}")
    finally:
        try:
            imap.logout()
        except Exception:
            pass


def main():
    login_user = sys.argv[1] if len(sys.argv) > 1 else None
    t = authorize()
    at = t["access_token"]
    claims = jwt_claims(at)
    print(f"token reply scope: {t.get('scope')}")
    if claims is None:
        print("access_token is OPAQUE (non-JWT) — no resource scope was granted")
    else:
        print(f"access_token aud : {claims.get('aud')}")
        print(f"access_token scp : {claims.get('scp')}")
        print(f"access_token tid : {claims.get('tid')}  appid: {claims.get('appid')}")
    user = (jwt_claims(t["id_token"] or "").get("preferred_username")
            if t.get("id_token") else None) or (claims or {}).get("preferred_username") or (claims or {}).get("upn")
    print(f"id_token preferred_username: {user}")
    if not user:
        sys.exit("No usable user claim; cannot build XOAUTH2 string.")
    imap_probe(login_user or user, at)
    if login_user and login_user.lower() != user.lower():
        print(f"(retry with token owner {user})")
        imap_probe(user, at)


if __name__ == "__main__":
    main()
