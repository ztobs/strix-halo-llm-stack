#!/bin/bash
# Print the first API key from the unified config.yaml (apiKeys:).
set -euo pipefail
python3 - "$HOME/AI/llama-swap/config.yaml" <<'PY'
import re
import sys

path = sys.argv[1]
try:
    lines = open(path).read().splitlines()
except OSError:
    sys.exit(1)
try:
    i = next(i for i, l in enumerate(lines) if l.strip() == "apiKeys:")
except StopIteration:
    sys.exit(1)
for line in lines[i + 1:]:
    m = re.match(r"^\s+-\s+(.*)$", line)
    if not m:
        if line.strip():
            break
        continue
    v = m.group(1).strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
        v = v[1:-1]
    if v:
        print(v)
        sys.exit(0)
sys.exit(1)
PY
