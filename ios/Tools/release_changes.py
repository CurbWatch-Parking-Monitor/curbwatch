"""Decide on Linux whether a stable release needs a TestFlight build."""

import json
import os
import subprocess


def deployments():
    # Skips never enter the environment. A failed upload must not advance the baseline.
    page = 1
    while True:
        path = f"repos/{{owner}}/{{repo}}/deployments?environment=ios-testflight&per_page=100&page={page}"
        batch = json.loads(subprocess.check_output(["gh", "api", path]))
        yield from batch
        if len(batch) < 100:
            return
        page += 1


def last_upload():
    for deployment in deployments():
        path = f"repos/{{owner}}/{{repo}}/deployments/{deployment['id']}/statuses"
        states = subprocess.check_output(["gh", "api", path, "--jq", ".[].state"], text=True)
        if "success" in states.splitlines():
            return deployment["sha"]
    return None


def needs_build(base):
    if base is None:
        return True
    # City seeds are inputs to simulator fixtures only. The app loads the signed-in catalog.
    changes = subprocess.check_output([
        "git", "diff", "--name-only", base, "HEAD", "--",
        "ios/CurbWatch/", "ios/CurbWatch.xcodeproj/", "ios/CurbWatch.entitlements",
        "ios/Support/", "ios/project.yml",
        "ios/Tools/upload_testflight.py", ":(exclude)ios/CurbWatch/Resources/syracuse-risk.json",
        ":(glob,exclude)ios/**/*.md",
    ])
    return bool(changes)


if __name__ == "__main__":
    base = last_upload()
    build = needs_build(base)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        if base is None:
            print("First TestFlight build.", file=summary)
        elif build:
            print(f"iOS inputs changed since the last TestFlight upload ({base[:12]}).", file=summary)
        else:
            print(f"No iOS changes since the last TestFlight upload ({base[:12]}). "
                  "Skipping simulator and TestFlight jobs.", file=summary)
    print("build" if build else "skip")
