import json
import os
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
services = json.loads(os.environ["CHANGED_IMAGES"])
tag = os.environ["IMAGE_TAG"]
org = os.environ["GHCR_ORG"].lower()

if not re.fullmatch(r"[a-f0-9]{7,40}", tag) or not re.fullmatch(r"[a-z0-9][a-z0-9-]*", org):
    raise SystemExit("Invalid GHCR organization or Git SHA tag")

for service in services:
    if not isinstance(service, str) or not re.fullmatch(r"[a-z][a-z0-9-]*", service):
        raise SystemExit("Invalid service name")
    image = f"ghcr.io/{org}/{service}"
    if service == "cronjobs":
        path = root / "cluster/gitops-platform.yaml"
        pattern = r'(?m)(^cronjobs:\n  image: )[^\n]+$'
        replacement = rf'\g<1>{image}:{tag}'
    else:
        path = root / "services" / service / "values.yaml"
        pattern = r'(?m)(^image:\n  repository: )[^\n]+(\n  tag: )[^\n]+$'
        replacement = rf'\g<1>{image}\g<2>"{tag}"'
    output, count = re.subn(pattern, replacement, path.read_text())
    if count != 1:
        raise SystemExit(f"Expected one image setting in {path}")
    path.write_text(output)
