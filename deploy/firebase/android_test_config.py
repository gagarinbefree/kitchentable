"""Write the public Flutter SDK configuration for KitchenTable's test Android app."""
import base64
import json
from pathlib import Path

from bootstrap import REPO_ID, firebase, run


def main():
    project = f"kitchentable-{REPO_ID}-test"
    package = "com.example.kitchentable"
    token = run("gcloud", "auth", "print-access-token")
    apps = firebase("GET", f"projects/{project}/androidApps", token, project)
    app = next(app for app in apps["apps"] if app["packageName"] == package)
    response = firebase("GET", app["name"] + "/config", token, project)
    config = json.loads(base64.b64decode(response["configFileContents"]))
    client = next(item for item in config["client"]
                  if item["client_info"]["android_client_info"]["package_name"] == package)
    options = {
        "KT_FIREBASE_AUTH": True,
        "KT_FIREBASE_PROJECT": project,
        "KT_FIREBASE_APP": app["appId"],
        "KT_FIREBASE_SENDER": config["project_info"]["project_number"],
        "KT_FIREBASE_API_KEY": client["api_key"][0]["current_key"],
    }
    dest = Path(__file__).resolve().parents[2] / "client/config/firebase-test.json"
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(json.dumps(options, indent=2) + "\n", encoding="utf-8")
    print(f"Saved Android SDK config for {project}.")


if __name__ == "__main__":
    main()
