"""Check the KitchenTable Firestore rules against Firebase Rules API."""
import json
import os
from pathlib import Path
import sys
import urllib.error
import urllib.request

PROJECT = "kitchentable-1473277610-test"
RULES = Path(__file__).resolve().parents[2] / "firestore.rules"


def main():
    token = os.environ.get("GOOGLE_ACCESS_TOKEN") or sys.stdin.readline().strip()
    if not token:
        raise SystemExit("Provide a Google access token on standard input.")
    source = RULES.read_text(encoding="utf-8")
    path = "/databases/(default)/documents/subscribers/100001/contacts/100004"

    def case(user, method, expectation, document=path):
        request = {"path": document, "method": method}
        if user is not None:
            request["auth"] = {"uid": user}
        return {"request": request, "expectation": expectation}

    tests = [
        case("100001", "get", "ALLOW"),
        case("100001", "list", "ALLOW"),
        case("100004", "get", "DENY"),
        case("100004", "list", "DENY"),
        case(None, "get", "DENY"),
        case("100001", "create", "DENY"),
        case("100001", "update", "DENY"),
        case("100001", "delete", "DENY"),
        case("100001", "get", "DENY",
             "/databases/(default)/documents/subscribers/100004/contacts/100001"),
        case("100001", "get", "DENY",
             "/databases/(default)/documents/subscribers/100001/private/key"),
        case("100001", "get", "ALLOW",
             "/databases/(default)/documents/subscribers/100001/messages/00000000000000000042"),
        case("100001", "list", "ALLOW",
             "/databases/(default)/documents/subscribers/100001/messages/00000000000000000042"),
        case("100004", "get", "DENY",
             "/databases/(default)/documents/subscribers/100001/messages/00000000000000000042"),
        case(None, "get", "DENY",
             "/databases/(default)/documents/subscribers/100001/messages/00000000000000000042"),
        case("100001", "create", "DENY",
             "/databases/(default)/documents/subscribers/100001/messages/00000000000000000042"),
        case("100001", "update", "DENY",
             "/databases/(default)/documents/subscribers/100001/messages/00000000000000000042"),
        case("100001", "delete", "DENY",
             "/databases/(default)/documents/subscribers/100001/messages/00000000000000000042"),
    ]
    body = {"source": {"files": [{"name": "firestore.rules", "content": source}]},
            "testSuite": {"testCases": tests}}
    req = urllib.request.Request(
        f"https://firebaserules.googleapis.com/v1/projects/{PROJECT}:test",
        data=json.dumps(body).encode(), method="POST",
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json",
                 "X-Goog-User-Project": PROJECT})
    try:
        with urllib.request.urlopen(req, timeout=60) as response:
            result = json.load(response)
    except urllib.error.HTTPError as error:
        raise SystemExit(f"Firebase Rules API returned HTTP {error.code}") from error
    results = result.get("testResults", [])
    failed = [index + 1 for index, entry in enumerate(results) if entry.get("state") != "SUCCESS"]
    if len(results) != len(tests) or failed:
        raise SystemExit(f"Security rules test failure: cases {failed}, results {len(results)}/{len(tests)}")
    print(f"Passed {len(results)} Firestore security rules checks.")


if __name__ == "__main__":
    main()
