"""Provision one KitchenTable Firebase Spark environment from an authenticated admin workstation."""
import argparse
import json
import shutil
import subprocess
import time
import urllib.error
import urllib.request

REPO = "gagarinbefree/kitchentable"
REPO_ID = "1473277610"
OWNER_ID = "5535510"
POOL = "github-kitchentable"
PROVIDER = "github-actions"


def run(tool, *args):
    executable = shutil.which(tool)
    if not executable:
        raise SystemExit(f"{tool} is missing from PATH")
    return subprocess.check_output([executable, *args], text=True, encoding="utf-8").strip()


def cloud(*args):
    return json.loads(run("gcloud", *args, "--quiet", "--format=json") or "null")


def firebase(method, path, token, project):
    req = urllib.request.Request("https://firebase.googleapis.com/v1beta1/" + path,
        data=b"{}" if method == "POST" else None, method=method,
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json",
                 "X-Goog-User-Project": project})
    with urllib.request.urlopen(req, timeout=30) as response:
        return json.load(response)


def enable_firebase(project):
    token = run("gcloud", "auth", "print-access-token")
    path = f"projects/{project}"
    try:
        info = firebase("GET", path, token, project)
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
    else:
        if info.get("projectId") != project:
            raise RuntimeError("Unexpected Firebase project")
        return
    op = firebase("POST", path + ":addFirebase", token, project)
    for _ in range(90):
        if op.get("done"):
            if "error" in op:
                raise RuntimeError(op["error"]["message"])
            if firebase("GET", path, token, project).get("projectId") != project:
                raise RuntimeError("Firebase project was not initialized")
            return
        time.sleep(2)
        op = firebase("GET", op["name"], token, project)
    raise TimeoutError("Firebase setup is still pending; rerun to inspect the project")


def configure(stage):
    project = f"kitchentable-{REPO_ID}-{stage}"
    environment = "firebase-test" if stage == "test" else "firebase-production"
    scope = ["--project", project]
    try:
        info = cloud("projects", "describe", project)
    except subprocess.CalledProcessError:
        cloud("projects", "create", project, "--name=KitchenTable " + stage,
              f"--labels=kitchentable-repo={REPO_ID},stage={stage}")
        info = cloud("projects", "describe", project)
    labels = info.get("labels", {})
    if labels.get("kitchentable-repo") != REPO_ID or labels.get("stage") != stage:
        raise RuntimeError("Refusing to configure a project without the expected repository and stage labels")
    number = str(info["projectNumber"])
    billing = cloud("billing", "projects", "describe", project)
    if billing.get("billingEnabled") or billing.get("billingAccountName"):
        raise RuntimeError("This project has a linked billing account; Spark is required")
    cloud("services", "enable", "firebase.googleapis.com", "firebaserules.googleapis.com",
          "iam.googleapis.com", "iamcredentials.googleapis.com", "sts.googleapis.com",
          "cloudresourcemanager.googleapis.com", *scope)
    enable_firebase(project)

    root = ["iam", "workload-identity-pools"]
    location = [*scope, "--location=global"]
    pool_name = f"projects/{number}/locations/global/workloadIdentityPools/{POOL}"
    if not any(p["name"] == pool_name for p in cloud(*root, "list", *location)):
        cloud(*root, "create", POOL, *location, "--display-name=KitchenTable GitHub")
    pool = cloud(*root, "describe", POOL, *location)
    if pool.get("disabled") or pool.get("state") != "ACTIVE":
        raise RuntimeError("The identity pool is not active")

    provider_name = pool_name + "/providers/" + PROVIDER
    provider_scope = [*location, "--workload-identity-pool=" + POOL]
    workflow = REPO + "/.github/workflows/firebase.yml@refs/heads/main"
    claims = {"repository_id": REPO_ID, "repository_owner_id": OWNER_ID,
              "ref": "refs/heads/main", "event_name": "workflow_dispatch",
              "environment": environment, "workflow_ref": workflow}
    condition = " && ".join(f"assertion.{k} == '{v}'" for k, v in claims.items())
    mapping = {"google.subject": "assertion.sub"}
    mapping.update({"attribute." + k: "assertion." + k for k in claims})
    issuer = "https://token.actions.githubusercontent.com"
    providers = cloud(*root, "providers", "list", *provider_scope)
    if any(p["name"] != provider_name for p in providers):
        raise RuntimeError("A dedicated single-provider pool is required")
    if not providers:
        cloud(*root, "providers", "create-oidc", PROVIDER, *provider_scope,
              "--issuer-uri=" + issuer, "--attribute-condition=" + condition,
              "--attribute-mapping=" + ",".join(k + "=" + v for k, v in mapping.items()))
    actual = cloud(*root, "providers", "describe", PROVIDER, *provider_scope)
    if (actual.get("attributeCondition") != condition or actual.get("attributeMapping") != mapping
            or actual.get("oidc", {}).get("issuerUri") != issuer or actual["oidc"].get("allowedAudiences")
            or actual.get("disabled") or actual.get("state") != "ACTIVE"):
        raise RuntimeError("The Google OIDC provider does not match the intended trust boundary")

    email = f"firebase-rules@{project}.iam.gserviceaccount.com"
    if not any(sa["email"] == email for sa in cloud("iam", "service-accounts", "list", *scope)):
        cloud("iam", "service-accounts", "create", "firebase-rules", *scope,
              "--display-name=KitchenTable Firebase Rules")
    cloud("iam", "service-accounts", "add-iam-policy-binding", email, *scope,
          "--role=roles/iam.workloadIdentityUser",
          f"--member=principalSet://iam.googleapis.com/{pool_name}/attribute.repository_id/{REPO_ID}")
    cloud("projects", "add-iam-policy-binding", project, "--condition=None",
          "--role=roles/firebaserules.admin", "--member=serviceAccount:" + email)
    for name, value in {"FIREBASE_PROJECT_ID": project, "GCP_WORKLOAD_IDENTITY_PROVIDER": provider_name,
                        "GCP_DEPLOY_SERVICE_ACCOUNT": email}.items():
        run("gh", "variable", "set", name, "--repo", REPO, "--env", environment, "--body", value)
    print(f"{environment}: {project}; Google OIDC trust and GitHub variables configured.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=["test", "prod"])
    try:
        configure(parser.parse_args().stage)
    except urllib.error.HTTPError as error:
        detail = json.loads(error.read()).get("error", {}).get("message", error.reason)
        raise SystemExit(f"Firebase API returned HTTP {error.code}: {detail}") from None
