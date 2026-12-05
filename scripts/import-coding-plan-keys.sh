#!/bin/bash
# Stores team Coding Plan keys in the login Keychain, where Liang reads
# them (service "Liang Coding Plan", account = provider). Run it yourself, once:
#   scripts/import-coding-plan-keys.sh path/to/coding-plans.local.json
# The keys never print. Re-running replaces them.
set -euo pipefail

FILE="${1:?usage: scripts/import-coding-plan-keys.sh path/to/coding-plans.local.json}"
[ -f "$FILE" ] || { echo "Not found: $FILE" >&2; exit 1; }

/usr/bin/python3 - "$FILE" <<'PY'
import json, subprocess, sys

with open(sys.argv[1]) as input_file:
    accounts = json.load(input_file).get("accounts") or []
for entry in accounts:
    provider = entry.get("provider")
    if provider not in ("minimax", "glm", "deepseek"):
        continue
    key = entry.get("api_key")
    if not key:
        continue
    try:
        result = subprocess.run(
            ["/usr/bin/security", "add-generic-password", "-U",
             "-s", "Liang Coding Plan", "-a", provider,
             "-l", f"Liang Coding Plan ({entry.get('label') or provider})",
             "-w", key],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        stored = result.returncode == 0
    except (subprocess.SubprocessError, OSError, TypeError, ValueError):
        stored = False
    if not stored:
        sys.exit(f"Keychain write failed: {provider}")
    print(f"stored: {provider}")
PY
