"""Fetch the public Web SDK and App Check settings for the KitchenTable test PWA."""
import json
from pathlib import Path
import urllib.request

from bootstrap import REPO_ID, run


def main():
    project = f"kitchentable-{REPO_ID}-test"
    app = "1:795711864884:web:28aa05472b65946e47ca61"
    number = app.split(":")[1]
    token = run("gcloud", "auth", "print-access-token")

    def fetch(url):
        request = urllib.request.Request(url, headers={
            "Authorization": "Bearer " + token, "X-Goog-User-Project": project,
        })
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)

    sdk = fetch(f"https://firebase.googleapis.com/v1beta1/projects/{project}/webApps/{app}/config")
    provider = fetch(f"https://firebaseappcheck.googleapis.com/v1/projects/{number}/apps/{app}/recaptchaEnterpriseConfig")
    if sdk["appId"] != app or sdk["projectId"] != project or sdk["messagingSenderId"] != number:
        raise ValueError("Unexpected Firebase web application")
    options = {
        "KT_FIREBASE_API_KEY": sdk["apiKey"],
        "KT_FIREBASE_APP": app,
        "KT_FIREBASE_PROJECT": project,
        "KT_FIREBASE_SENDER": number,
        "KT_FIREBASE_AUTH_DOMAIN": sdk["authDomain"],
        "KT_WEB_APPCHECK_SITE_KEY": provider["siteKey"],
    }
    dest = Path(__file__).resolve().parents[2] / "client/config/firebase-web-test.json"
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(json.dumps(options, indent=2) + "\n", encoding="utf-8")
    print(f"Saved test Web SDK config for {project}.")


if __name__ == "__main__":
    main()
