#!/usr/bin/env bash
set -euo pipefail
python_command=python3
if command -v cygpath >/dev/null 2>&1; then
  python_command=python
fi
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
repo=${1:?pass the GitOps clone URL}
"$python_command" - "$root" "$repo" <<'PY'
from pathlib import Path
import re
from sys import argv
from urllib.parse import urlsplit

root, url = Path(argv[1]), argv[2]
parsed = urlsplit(url)
if (
    parsed.scheme not in ("http", "https", "ssh")
    or not parsed.hostname
    or parsed.password
    or (parsed.username is not None and parsed.scheme != "ssh")
    or parsed.query or parsed.fragment
    or any(char.isspace() for char in url)
):
    raise SystemExit("Use a credential-free HTTP(S) or SSH repository URL")

pattern = re.compile(r"^(\s*(?:-\s+)?repoURL:\s*)([^\s]+)$", re.MULTILINE)
root_manifest = root / "argocd/root.yaml"
old = pattern.search(root_manifest.read_text()).group(2)
local = {old, "https://github.com/YOUR_ORG/hostel-gitops.git"}
paths = sorted((root / "argocd").glob("*.yaml")) + sorted((root / "monitoring").glob("*.yaml"))
for manifest in paths:
    manifest.write_text(pattern.sub(
        lambda match: match.group(1) + url if match.group(2) in local else match.group(0),
        manifest.read_text(),
    ))
PY
