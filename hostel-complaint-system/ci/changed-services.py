import json
import re
import subprocess
import sys
from pathlib import Path

services = {path.parent.name for path in Path("services").glob("*/Dockerfile")}
before = sys.argv[1] if len(sys.argv) > 1 else ""
if not re.fullmatch(r"[a-f0-9]{7,64}", before) or not before.strip("0") or subprocess.run(
    ["git", "cat-file", "-e", f"{before}^{{commit}}"], capture_output=True
).returncode:
    print(json.dumps(sorted(services | {"cronjobs"})))
else:
    paths = subprocess.check_output(
        ["git", "diff", "--name-only", "--no-renames", "--relative", "-z", before, "HEAD", "--", "."], text=True
    ).split("\0")
    changed = set()
    for path in paths:
        parts = path.split("/")
        if parts[0] in ("shared", "Dockerfile", ".dockerignore"):
            changed.update(services)
        if parts[0] == ".dockerignore" or parts[0] == "cronjobs":
            changed.add("cronjobs")
        if len(parts) > 2 and parts[0] == "services" and parts[1] in services:
            changed.add(parts[1])
    print(json.dumps(sorted(changed)))
