"""List or delete old images of one repository in Harbor's mirror project."""
import base64
import json
import os
import re
import subprocess
import urllib.request

REPOSITORY = os.environ["REPOSITORY"]
KEEP = int(os.environ["KEEP"])
DELETE = os.environ["DELETE"] == "true"
if not re.fullmatch(r"[a-z0-9][a-z0-9._-]*", REPOSITORY) or KEEP < 0:
    raise SystemExit("Invalid repository or keep value.")

API = f"https://harbor.alialjaffer.com/api/v2.0/projects/mirror/repositories/{REPOSITORY}/artifacts"
AUTH = "Basic " + base64.b64encode(os.environ["HARBOR_AUTH"].encode()).decode()


def call(method, url):
    request = urllib.request.Request(url, method=method, headers={"Authorization": AUTH})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


artifacts, page = [], 1
while batch := json.loads(call("GET", f"{API}?with_tag=true&page_size=100&page={page}")):
    artifacts += batch
    page += 1
artifacts.sort(key=lambda a: a["push_time"], reverse=True)

in_git = set(re.findall(r"sha256:[0-9a-f]{64}", subprocess.check_output(["git", "grep", "-hE", "sha256:[0-9a-f]{64}"], text=True)))

failed = False
for index, artifact in enumerate(artifacts):
    digest = artifact["digest"]
    tags = [tag["name"] for tag in artifact.get("tags") or []]
    if digest in in_git:
        action = "keep (in git)"
    elif any(tag.startswith("cache-") for tag in tags):
        action = "keep (cache)"
    elif index < KEEP:
        action = "keep (newest)"
    elif not DELETE:
        action = "would delete"
    else:
        try:
            call("DELETE", f"{API}/{digest}")
            action = "deleted"
        except urllib.error.HTTPError as error:
            action, failed = f"FAILED (HTTP {error.code})", True
    print(f"{action:16} {digest[:19]} {artifact['push_time'][:10]} {','.join(tags)[:60]}")
raise SystemExit(failed)
