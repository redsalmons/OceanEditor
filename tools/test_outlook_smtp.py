#!/usr/bin/env python3
"""Compare Outlook SMTP authentication on two endpoints without sending mail.

  python3 tools/test_outlook_smtp.py

Zero dependencies beyond the stdlib. The Entra registration is the same
"Mobile and desktop" public client used by the app (http://localhost, port ignored),
so a throwaway loopback listener can capture the code — unlike the app's WebView
intercept, this is a diagnostic harness, not shipped code.
"""
import base64
import hashlib
import http.server
import json
import os
import re
import secrets
import smtplib
import ssl
import sys
import urllib.parse
import urllib.request
import webbrowser

CLIENT_ID = os.environ.get("OD_MS_CLIENT_ID", "your-microsoft-client-id")
SCOPE = ("openid email profile offline_access "
         "https://outlook.office.com/IMAP.AccessAsUser.All "
         "https://outlook.office.com/SMTP.Send")
AUTH_URL = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
TOKEN_URL = "https://login.microsoftonline.com/common/oauth2/v2.0/token"
SMTP_HOSTS = ("smtp-mail.outlook.com", "smtp.office365.com")


def post(url, form):
    req = urllib.request.Request(url, data=urllib.parse.urlencode(form).encode(),
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    with urllib.request.urlopen(req) as r:
        return json.loads(r.read())


def authorize():
    """Loopback code flow: browser consent -> code -> tokens. Returns (access_token, email)."""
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
        "scope": SCOPE, "state": state, "code_challenge": challenge,
        "code_challenge_method": "S256"})
    print("Opening browser for Microsoft consent (waiting up to 3 minutes)...", flush=True)
    webbrowser.open(f"{AUTH_URL}?{query}")
    srv.timeout = 180
    srv.handle_request()  # single callback, then we're done
    srv.server_close()

    params = code_box
    if not params:
        sys.exit("No OAuth callback received.")
    if params.get("state", [""])[0] != state:
        sys.exit("state mismatch")
    if "error" in params:
        sys.exit(f"denied: {params['error'][0]} {params.get('error_description', [''])[0]}")
    t = post(TOKEN_URL, {"client_id": CLIENT_ID, "grant_type": "authorization_code",
                         "code": params["code"][0], "redirect_uri": redirect,
                         "code_verifier": verifier})
    scopes = t.get("scope", "").lower().split()
    if not scopes:
        sys.exit("Token response omitted scope; cannot confirm SMTP.Send.")
    if not {"smtp.send", "https://outlook.office.com/smtp.send"}.intersection(scopes):
        sys.exit("Token response did not grant SMTP.Send; skipped SMTP AUTH.")
    print("Token response confirms SMTP.Send.", flush=True)
    email = json.loads(base64.urlsafe_b64decode(
        t["id_token"].split(".")[1] + "==")).get("preferred_username", "")
    return t["access_token"], email


def smtp_probe(host, auth):
    stage = "connect"
    try:
        with smtplib.SMTP(host, 587, timeout=20) as smtp:
            stage = "STARTTLS"
            smtp.starttls(context=ssl.create_default_context())
            stage = "EHLO"
            smtp.ehlo()
            if "XOAUTH2" not in smtp.esmtp_features.get("auth", "").upper().split():
                print(f"{host}: XOAUTH2 not advertised after STARTTLS")
                return False
            stage = "AUTH XOAUTH2"
            code, reply = smtp.docmd("AUTH", f"XOAUTH2 {auth}")
            if code == 334:
                code, reply = smtp.docmd("")
            status = re.match(rb"\d\.\d{1,3}\.\d{1,3}\b", reply)
            detail = status[0].decode() if status else ""
            if b"smtpclientauthentication is disabled for the mailbox" in reply.lower():
                detail += " (SMTP AUTH disabled for mailbox)"
            print(f"{host}: {stage} -> {code} {detail}", flush=True)
            return code == 235
    except (OSError, smtplib.SMTPException) as exc:
        print(f"{host}: {stage} failed ({type(exc).__name__})", flush=True)
        return False


def main():
    if sys.argv[1:]:
        sys.exit("Usage: python3 tools/test_outlook_smtp.py (AUTH only)")
    token, user = authorize()
    print(f"Authorized as {user or '(email claim empty)'}", flush=True)
    if not user:
        sys.exit("No preferred_username in ID token; no SMTP probes performed.")
    auth = base64.b64encode(f"user={user}\x01auth=Bearer {token}\x01\x01".encode()).decode()
    results = [smtp_probe(host, auth) for host in SMTP_HOSTS]
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
