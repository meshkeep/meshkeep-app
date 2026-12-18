#!/usr/bin/env python3
"""Set up external TestFlight testing for Meshkeep through the App Store Connect API.

Idempotent: every step looks first and only creates or patches what differs.
Reads ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_P8 from the environment and never prints them.
"""
import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt  # PyJWT, with cryptography for ES256

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = "m0lte.meshkeep"
GROUP = "Field test"
LOCALE = "en-US"
DESCRIPTION = (
    "Meshkeep is a MeshCore client for field use. It connects to a MeshCore "
    "radio over Bluetooth to send and receive mesh messages."
)
PRIVACY_URL = "https://meshkeep.github.io/privacy.html"
FEEDBACK_EMAIL = "app-support@tomfanning.name"
REVIEW_NOTES = (
    "Meshkeep is a client for a MeshCore LoRa radio, which connects over Bluetooth; the reviewer will not have one. "
    "Without a radio the app opens to its connect screen, and the app settings and About screens can be viewed. "
    "No account or sign-in is needed."
)
WHAT_TO_TEST = (
    "Pair a MeshCore radio, send and receive messages, and check the map and contact list. "
    "Report problems by email to " + FEEDBACK_EMAIL + "."
)
PROCESSING_TIMEOUT_SECONDS = 30 * 60
PROCESSING_POLL_SECONDS = 60


def token():
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
        os.environ["ASC_KEY_P8"],
        algorithm="ES256",
        headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


_tok = None
_tok_issued = None


def call(method, path, body=None, query=None, ok_404=False):
    global _tok, _tok_issued
    now = time.time()
    if _tok is None or now - _tok_issued >= 600:
        _tok = token()
        _tok_issued = now
    url = API + path + ("?" + urllib.parse.urlencode(query) if query else "")
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Bearer " + _tok)
    if data:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        if ok_404 and e.code == 404:
            return None
        detail = e.read().decode("utf-8", "replace")
        try:
            errs = json.loads(detail).get("errors", [])
            detail = "; ".join("%s: %s" % (x.get("code"), x.get("detail") or x.get("title")) for x in errs)
        except ValueError:
            detail = detail[:300]
        sys.exit("::error::%s %s failed (%d): %s" % (method, path, e.code, detail))


def log(msg):
    print(msg, flush=True)


def find_app():
    r = call("GET", "/v1/apps", query={"filter[bundleId]": BUNDLE_ID})
    if not r["data"]:
        sys.exit("::error::No app with bundle ID %s in App Store Connect." % BUNDLE_ID)
    return r["data"][0]["id"]


def ensure_group(app):
    r = call("GET", "/v1/apps/%s/betaGroups" % app, query={"limit": 200})
    for g in r["data"]:
        a = g["attributes"]
        if a["name"] == GROUP and not a.get("isInternalGroup"):
            if not a.get("publicLinkEnabled"):
                g = call("PATCH", "/v1/betaGroups/" + g["id"], {"data": {
                    "type": "betaGroups", "id": g["id"], "attributes": {"publicLinkEnabled": True}}})["data"]
                log("Enabled the public link on group '%s'." % GROUP)
            else:
                log("Group '%s' exists." % GROUP)
            return g
    g = call("POST", "/v1/betaGroups", {"data": {
        "type": "betaGroups",
        "attributes": {"name": GROUP, "isInternalGroup": False, "publicLinkEnabled": True,
                       "publicLinkLimitEnabled": False, "feedbackEnabled": True},
        "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})["data"]
    log("Created group '%s'." % GROUP)
    return g


def ensure_app_localization(app):
    want = {"description": DESCRIPTION, "feedbackEmail": FEEDBACK_EMAIL, "privacyPolicyUrl": PRIVACY_URL}
    r = call("GET", "/v1/apps/%s/betaAppLocalizations" % app, query={"limit": 200})
    for loc in r["data"]:
        if loc["attributes"]["locale"] == LOCALE:
            if any(loc["attributes"].get(k) != v for k, v in want.items()):
                call("PATCH", "/v1/betaAppLocalizations/" + loc["id"], {"data": {
                    "type": "betaAppLocalizations", "id": loc["id"], "attributes": want}})
                log("Updated beta app localisation.")
            else:
                log("Beta app localisation is current.")
            return
    call("POST", "/v1/betaAppLocalizations", {"data": {
        "type": "betaAppLocalizations", "attributes": dict(want, locale=LOCALE),
        "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})
    log("Created beta app localisation.")


def ensure_review_detail(app, first, last, phone):
    want = {"contactFirstName": first, "contactLastName": last, "contactPhone": phone,
            "contactEmail": FEEDBACK_EMAIL, "demoAccountRequired": False, "notes": REVIEW_NOTES}
    d = call("GET", "/v1/apps/%s/betaAppReviewDetail" % app)["data"]
    if any(d["attributes"].get(k) != v for k, v in want.items()):
        call("PATCH", "/v1/betaAppReviewDetails/" + d["id"], {"data": {
            "type": "betaAppReviewDetails", "id": d["id"], "attributes": want}})
        log("Updated beta app review details.")
    else:
        log("Beta app review details are current.")


def wait_for_processed_build(app, version, fetch=None, clock=time.monotonic, sleep=time.sleep,
                            timeout=PROCESSING_TIMEOUT_SECONDS, interval=PROCESSING_POLL_SECONDS):
    if fetch is None:
        fetch = call
    deadline = clock() + timeout
    log("Waiting for App Store processing of version %s." % version)
    while True:
        r = fetch("GET", "/v1/builds", query={
            "filter[app]": app, "filter[preReleaseVersion.version]": version,
            "filter[expired]": "false", "filter[preReleaseVersion.platform]": "IOS",
            "sort": "-uploadedDate", "limit": 1})
        data = r.get("data") or []
        state = None
        if data:
            b = data[0]
            state = b["attributes"].get("processingState")
            if state == "VALID":
                log("Using build %s of version %s." % (b["attributes"]["version"], version))
                return b["id"]
            if state in ("FAILED", "INVALID"):
                sys.exit("::error::Build %s of version %s failed App Store processing (%s)."
                         % (b["id"], version, state))
        if clock() >= deadline:
            detail = " (processing state: %s)" % state if state else " (no build found)"
            sys.exit("::error::Timed out after %d minutes waiting for version %s to finish App Store processing%s."
                     % (timeout // 60, version, detail))
        sleep(interval)


def find_build(app, version):
    return wait_for_processed_build(app, version)


def ensure_whats_new(build):
    r = call("GET", "/v1/builds/%s/betaBuildLocalizations" % build, query={"limit": 200})
    for loc in r["data"]:
        if loc["attributes"]["locale"] == LOCALE:
            if loc["attributes"].get("whatsNew") != WHAT_TO_TEST:
                call("PATCH", "/v1/betaBuildLocalizations/" + loc["id"], {"data": {
                    "type": "betaBuildLocalizations", "id": loc["id"], "attributes": {"whatsNew": WHAT_TO_TEST}}})
                log("Updated what to test.")
            else:
                log("What to test is current.")
            return
    call("POST", "/v1/betaBuildLocalizations", {"data": {
        "type": "betaBuildLocalizations", "attributes": {"locale": LOCALE, "whatsNew": WHAT_TO_TEST},
        "relationships": {"build": {"data": {"type": "builds", "id": build}}}}})
    log("Created what to test.")


def ensure_in_group(group, build):
    r = call("GET", "/v1/builds", query={"filter[id]": build, "filter[betaGroups]": group})
    if r["data"]:
        log("Build is already in the group.")
        return
    call("POST", "/v1/betaGroups/%s/relationships/builds" % group,
         {"data": [{"type": "builds", "id": build}]})
    log("Added the build to the group.")


def ensure_submitted(build):
    r = call("GET", "/v1/builds/%s/betaAppReviewSubmission" % build, ok_404=True)
    if r and r.get("data"):
        log("Beta app review: %s." % r["data"]["attributes"].get("betaReviewState"))
        return
    call("POST", "/v1/betaAppReviewSubmissions", {"data": {
        "type": "betaAppReviewSubmissions",
        "relationships": {"build": {"data": {"type": "builds", "id": build}}}}})
    log("Submitted for beta app review.")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--version", required=True)
    a = p.parse_args()
    for v in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_P8",
              "ASC_REVIEW_FIRST_NAME", "ASC_REVIEW_LAST_NAME", "ASC_REVIEW_PHONE"):
        if not os.environ.get(v):
            sys.exit("::error::%s is not set." % v)
    app = find_app()
    group = ensure_group(app)
    ensure_app_localization(app)
    ensure_review_detail(app, os.environ["ASC_REVIEW_FIRST_NAME"], os.environ["ASC_REVIEW_LAST_NAME"],
                         os.environ["ASC_REVIEW_PHONE"])
    build = find_build(app, a.version)
    ensure_whats_new(build)
    ensure_in_group(group["id"], build)
    ensure_submitted(build)
    link = call("GET", "/v1/betaGroups/" + group["id"])["data"]["attributes"].get("publicLink")
    log("Public link: %s" % (link or "(not yet issued; open the group in App Store Connect)"))


if __name__ == "__main__":
    main()
