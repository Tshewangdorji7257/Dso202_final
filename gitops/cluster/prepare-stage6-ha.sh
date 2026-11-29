#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python_command=python3
if command -v cygpath >/dev/null 2>&1; then
  python_command=python
fi
worktree=${1:-"$root"}
"$python_command" - "$worktree/services" <<'PY'
import re
from pathlib import Path
from sys import argv
for path in sorted(Path(argv[1]).glob("*/values.yaml")):
    original = path.read_text()
    updated = re.sub(r"^replicas: 1$", "replicas: 2", original, flags=re.M)
    if path.parent.name == "announcement":
        updated = re.sub(r"^  minReplicas: 1$", "  minReplicas: 2", updated, flags=re.M)
    if original != updated:
        path.write_text(updated)
        print(path.parent.name)
PY
echo 'Review, commit and push these temporary replica changes to the tracked GitOps branch.'
