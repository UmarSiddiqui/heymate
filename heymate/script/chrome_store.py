#!/usr/bin/env python3
"""Upload and publish the HeyMate Chrome extension through the Chrome Web Store API (v2).

Credentials live only in the login keychain (service "heymate-chrome-store"),
never in the repo, the shell history or a process argument list.

  python3 heymate/script/chrome_store.py setup
      One time. Asks for the Google OAuth client ID and secret (a "Desktop app"
      client in a Google Cloud project with the Chrome Web Store API enabled)
      and the publisher ID, opens Google's consent page in the browser, and
      stores the refresh token. See heymate/docs/releasing.md.

  python3 heymate/script/chrome_store.py status
      Shows the published and submitted versions on the Store.

  python3 heymate/script/chrome_store.py zip [--dir DIR] [--out FILE]
      Builds the Store zip (manifest "key" removed) without uploading.

  python3 heymate/script/chrome_store.py publish [--dir DIR] [--if-configured]
      Uploads the extension and submits it for review, but only if its
      manifest version is newer than what the Store already has.

Run it with `python3 -I` so nothing from the current folder is imported.
"""

import argparse
import base64
import hashlib
import http.server
import io
import json
import os
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
import zipfile
from pathlib import Path

ITEM_ID = "lcicnpallfeackmhjcaaddmpdhnglfci"
SERVICE = "heymate-chrome-store"
SCOPE = "https://www.googleapis.com/auth/chromewebstore"
API = "https://chromewebstore.googleapis.com"
TOKEN_URL = "https://oauth2.googleapis.com/token"
AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
DEFAULT_DIR = Path(__file__).resolve().parent.parent / "browser" / "extension"
KEYS = ("client-id", "client-secret", "refresh-token", "publisher-id")


class StoreError(Exception):
    pass


# ── Keychain ────────────────────────────────────────────────────────────────

def keychain_get(account):
    result = subprocess.run(
        ["security", "find-generic-password", "-s", SERVICE, "-a", account, "-w"],
        capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


def keychain_set(account, value):
    if any(c in value for c in '"\\\n\r') or not value:
        raise StoreError(f"refusing to store an empty or oddly quoted {account}.")
    # `security -i` reads the command from stdin, so the secret never shows up
    # in a process argument list.
    command = f'add-generic-password -U -s {SERVICE} -a {account} -l "HeyMate Chrome Web Store" -w "{value}"\n'
    result = subprocess.run(["security", "-i"], input=command, capture_output=True, text=True)
    if result.returncode != 0 or keychain_get(account) != value:
        raise StoreError(f"could not save {account} in the login keychain.")


def credentials():
    values = {key: keychain_get(key) for key in KEYS}
    missing = [key for key, value in values.items() if not value]
    return values, missing


# ── HTTP ────────────────────────────────────────────────────────────────────

def request(method, url, token=None, body=None, content_type=None, form=None):
    headers = {}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = body
    if form is not None:
        data = urllib.parse.urlencode(form).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    elif content_type:
        headers["Content-Type"] = content_type
    if method == "POST" and data is None:
        data = b""
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=120) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")
        try:
            parsed = json.loads(detail)
            detail = parsed.get("error_description") or parsed.get("error", {}).get("message") or detail
        except (ValueError, AttributeError):
            pass
        raise StoreError(f"{method} {url.split('?')[0]} failed ({error.code}): {detail}") from None
    return json.loads(raw) if raw.strip() else {}


def access_token(creds):
    response = request("POST", TOKEN_URL, form={
        "client_id": creds["client-id"],
        "client_secret": creds["client-secret"],
        "refresh_token": creds["refresh-token"],
        "grant_type": "refresh_token",
    })
    token = response.get("access_token")
    if not token:
        raise StoreError("Google returned no access token. Run setup again.")
    return token


def item_name(creds):
    return f"publishers/{creds['publisher-id']}/items/{ITEM_ID}"


def fetch_status(creds, token):
    return request("GET", f"{API}/v2/{item_name(creds)}:fetchStatus", token=token)


def revision_versions(revision):
    return [c.get("crxVersion") for c in (revision or {}).get("distributionChannels", []) if c.get("crxVersion")]


# ── Packaging ───────────────────────────────────────────────────────────────

def version_tuple(version):
    return tuple(int(part) for part in version.split("."))


def build_zip(directory):
    directory = Path(directory)
    manifest = json.loads((directory / "manifest.json").read_text())
    # The Store signs with its own key; a "key" field makes the upload fail.
    manifest.pop("key", None)
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(directory.rglob("*")):
            relative = path.relative_to(directory)
            if path.is_dir() or any(part.startswith(".") for part in relative.parts):
                continue
            if relative.as_posix() == "manifest.json":
                archive.writestr("manifest.json", json.dumps(manifest, indent=2) + "\n")
            else:
                archive.write(path, relative.as_posix())
    return manifest["version"], buffer.getvalue()


# ── Commands ────────────────────────────────────────────────────────────────

def command_setup(_args):
    import getpass
    print("Chrome Web Store API setup. Values are saved in the login keychain only.\n")
    client_id = input("OAuth client ID (Desktop app): ").strip()
    client_secret = getpass.getpass("OAuth client secret (hidden): ").strip()
    publisher_id = input("Publisher ID (Developer Dashboard > Account): ").strip()
    if not (client_id and client_secret and publisher_id):
        raise StoreError("all three values are needed.")

    verifier = base64.urlsafe_b64encode(secrets.token_bytes(48)).rstrip(b"=").decode()
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(24)
    result = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            if query.get("state", [None])[0] != state:
                self.send_response(400)
                self.end_headers()
                return
            result["code"] = query.get("code", [None])[0]
            result["error"] = query.get("error", [None])[0]
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"HeyMate: done. You can close this tab and go back to the terminal.")

        def log_message(self, *_):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    redirect = f"http://127.0.0.1:{server.server_port}"
    url = AUTH_URL + "?" + urllib.parse.urlencode({
        "client_id": client_id,
        "redirect_uri": redirect,
        "response_type": "code",
        "scope": SCOPE,
        "access_type": "offline",
        "prompt": "consent",
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    })
    print("\nOpening Google's consent page. Sign in with the account that owns the HeyMate Store listing.")
    print(f"If no browser opens, visit:\n{url}\n")
    webbrowser.open(url)
    server.timeout = 300
    deadline = time.time() + 300
    while "code" not in result and "error" not in result and time.time() < deadline:
        server.handle_request()
    server.server_close()
    if not result.get("code"):
        raise StoreError(f"no authorization code ({result.get('error') or 'timed out'}).")

    tokens = request("POST", TOKEN_URL, form={
        "client_id": client_id,
        "client_secret": client_secret,
        "code": result["code"],
        "code_verifier": verifier,
        "redirect_uri": redirect,
        "grant_type": "authorization_code",
    })
    refresh = tokens.get("refresh_token")
    if not refresh:
        raise StoreError("Google returned no refresh token. Remove the app's access at myaccount.google.com/permissions and run setup again.")

    for account, value in (("client-id", client_id), ("client-secret", client_secret),
                           ("refresh-token", refresh), ("publisher-id", publisher_id)):
        keychain_set(account, value)
    print("Saved. Checking access to the Store item...")
    creds, _ = credentials()
    status = fetch_status(creds, tokens["access_token"])
    print_status(status)


def print_status(status):
    published = revision_versions(status.get("publishedItemRevisionStatus"))
    submitted = status.get("submittedItemRevisionStatus")
    print(f"Published: {', '.join(published) or 'none'}")
    if submitted:
        print(f"Submitted: {', '.join(revision_versions(submitted)) or '?'} ({submitted.get('state')})")
    if status.get("takenDown") or status.get("warned"):
        print("Warning: the item has a policy warning or takedown. Check the Developer Dashboard.")


def command_status(_args):
    creds, missing = credentials()
    if missing:
        raise StoreError(f"not set up (missing {', '.join(missing)}). Run: python3 -I {sys.argv[0]} setup")
    print_status(fetch_status(creds, access_token(creds)))


def command_zip(args):
    version, data = build_zip(args.dir)
    out = Path(args.out or f"heymate-chrome-{version}.zip")
    out.write_bytes(data)
    print(f"Wrote {out} ({len(data)} bytes, version {version})")


def command_publish(args):
    creds, missing = credentials()
    if missing:
        if args.if_configured:
            print("Chrome Web Store upload skipped: not set up (heymate/script/chrome_store.py setup).")
            return
        raise StoreError(f"not set up (missing {', '.join(missing)}). Run: python3 -I {sys.argv[0]} setup")

    version, data = build_zip(args.dir)
    token = access_token(creds)
    status = fetch_status(creds, token)
    submitted_revision = status.get("submittedItemRevisionStatus")
    known = revision_versions(status.get("publishedItemRevisionStatus")) + revision_versions(submitted_revision)
    newest = max(known, key=version_tuple) if known else None
    if newest and version_tuple(version) <= version_tuple(newest):
        print(f"Chrome extension {version}: the Store already has {newest}; nothing to upload.")
        return
    if submitted_revision and submitted_revision.get("state") == "PENDING_REVIEW":
        print(f"Note: {', '.join(revision_versions(submitted_revision))} is still in review; uploading {version} replaces that submission.")

    print(f"Uploading Chrome extension {version} ({len(data)} bytes)...")
    upload = request("POST", f"{API}/upload/v2/{item_name(creds)}:upload",
                     token=token, body=data, content_type="application/zip")
    state = upload.get("uploadState")
    deadline = time.time() + 300
    while state == "IN_PROGRESS" and time.time() < deadline:
        time.sleep(5)
        state = fetch_status(creds, token).get("lastAsyncUploadState")
    if state != "SUCCEEDED":
        raise StoreError(f"upload ended in state {state}.")

    result = request("POST", f"{API}/v2/{item_name(creds)}:publish", token=token,
                     body=json.dumps({"publishType": "DEFAULT_PUBLISH"}).encode(),
                     content_type="application/json")
    for warning in (result.get("warningInfo") or {}).get("warnings", []):
        print(f"Store warning: {warning.get('reason')}: {warning.get('description')}")
    print(f"Chrome extension {version} submitted ({result.get('state')}). Google reviews it before it reaches users.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("setup")
    sub.add_parser("status")
    zip_parser = sub.add_parser("zip")
    zip_parser.add_argument("--dir", default=DEFAULT_DIR)
    zip_parser.add_argument("--out")
    publish_parser = sub.add_parser("publish")
    publish_parser.add_argument("--dir", default=DEFAULT_DIR)
    publish_parser.add_argument("--if-configured", action="store_true",
                                help="skip quietly when the keychain has no credentials")
    args = parser.parse_args()
    handlers = {"setup": command_setup, "status": command_status, "zip": command_zip, "publish": command_publish}
    try:
        handlers[args.command](args)
    except StoreError as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)


if __name__ == "__main__":
    main()
