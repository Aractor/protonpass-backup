"""Read a Proton token's expiration and log reminders without saving state."""

import http.client
import json
import os
import re
import sys
import time
from datetime import datetime, timezone


API_HOST = "pass-api.proton.me"
APP_VERSION = "linux-pass-cli@2.8.2"
SESSION_PATH = "/account/v4/personal-access-token/session"
TOKEN_PATH = "/account/v4/personal-access-token/self"
HOUR = 3600
DAY = 24 * HOUR


class LookupUnavailable(Exception):
    pass


def request(method, path, headers=None, body=None):
    # Use a fixed HTTPS origin. Never follow redirects with credentials.
    connection = http.client.HTTPSConnection(API_HOST, timeout=15)
    try:
        request_headers = {"x-pm-appversion": APP_VERSION, "Accept": "application/json"}
        request_headers.update(headers or {})
        connection.request(method, path, body=body, headers=request_headers)
        response = connection.getresponse()
        if method == "DELETE":
            return response.status, {}
        payload = response.read(65537)
        if len(payload) > 65536:
            raise LookupUnavailable
        data = json.loads(payload)
        if not isinstance(data, dict):
            raise LookupUnavailable
        return response.status, data
    except (OSError, ValueError, http.client.HTTPException) as exc:
        raise LookupUnavailable from exc
    finally:
        connection.close()


def lookup(token_value):
    token, separator, key = token_value.partition("::")
    if not separator or not key or not re.fullmatch(r"pst_[A-Za-z0-9_-]{64}", token):
        return "rejected"

    # The CLI sends only the authentication segment. The vault key stays local.
    status, data = request("POST", SESSION_PATH, {"Content-Type": "application/json"},
                           json.dumps({"Token": token}))
    if data.get("Error") == "Invalid or expired personal access token":
        return "rejected"
    session = data.get("Session")
    if not 200 <= status < 300 or not isinstance(session, dict):
        raise LookupUnavailable
    uid, access = session.get("SessionUID"), session.get("AccessToken")
    if not isinstance(uid, str) or not uid or not isinstance(access, str) or not access:
        raise LookupUnavailable
    headers = {"x-pm-uid": uid, "Authorization": f"Bearer {access}"}
    try:
        status, data = request("GET", TOKEN_PATH, headers)
        metadata = data.get("PersonalAccessToken")
        if not 200 <= status < 300 or not isinstance(metadata, dict):
            raise LookupUnavailable
        expiration = metadata.get("ExpireTime")
        if type(expiration) is not int or not 0 < expiration <= 253402300799:
            raise LookupUnavailable
        return expiration
    finally:
        try:
            request("DELETE", "/core/v4/auth", headers)
        except LookupUnavailable:
            pass


def log(message):
    print(f"Proton Pass token: {message}", file=sys.stderr, flush=True)


def discover():
    next_log = 0
    while True:
        try:
            return lookup(os.environ.get("PROTON_PASS_PERSONAL_ACCESS_TOKEN", ""))
        except LookupUnavailable:
            now = time.monotonic()
            if now >= next_log:
                log("Could not verify expiration. Scheduled backups are paused while expiration lookup retries.")
                next_log = now + HOUR
            time.sleep(60)


def reminder(expiration, now):
    remaining = expiration - now
    if remaining <= 0:
        return ("expired", -remaining // HOUR), "The token has expired. Backups will not run until it is renewed."
    if remaining > 30 * DAY:
        return None

    utc = datetime.fromtimestamp(expiration, timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    days = (remaining + DAY - 1) // DAY if remaining <= 7 * DAY else 30
    return ("upcoming", days), f"The token expires within {days} day{'s' if days != 1 else ''} ({utc}). Renew it before expiration."


def monitor(state):
    if state == "rejected":
        while True:
            log("The token is expired, revoked, or invalid. Backups will not run until it is replaced.")
            time.sleep(HOUR)

    expiration = int(state)
    previous = None
    while True:
        notice = reminder(expiration, int(time.time()))
        if notice is not None:
            key, message = notice
            if key != previous:
                log(message)
                previous = key
        time.sleep(15)


if __name__ == "__main__":
    if sys.argv[1:] == ["discover"]:
        print(discover(), flush=True)
    elif sys.argv[1:] == ["monitor"]:
        monitor(os.environ["PROTON_PASS_TOKEN_EXPIRES_AT"])
    else:
        sys.exit("Expected 'discover' or 'monitor'.")
