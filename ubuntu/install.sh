#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" != 0 ] || { echo "Run this without sudo."; exit 1; }

script="${1:-$HOME/bin/start-remote-control.sh}"
[ -x "$script" ] || { echo "$script is missing or not executable."; exit 1; }

read -rp "Pi address: " pi
read -rp "Key: " key
[[ "$pi" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "That is not a valid address."; exit 1; }
[[ "$key" =~ ^[0-9a-f]{64}$ ]] || { echo "The key should be 64 letters and digits."; exit 1; }

mkdir -p ~/.local/bin ~/.config/pcswitch
install -m 755 pcswitch_session.py ~/.local/bin/pcswitch-session
PI="$pi" KEY="$key" SCRIPT="$(realpath "$script")" python3 - <<'PY'
import json, os
from pathlib import Path
path = Path.home() / ".config/pcswitch/config.json"
os.umask(0o077)
path.write_text(json.dumps({"pi": os.environ["PI"], "key": os.environ["KEY"], "script": os.environ["SCRIPT"]}, indent=2))
PY
echo "Done. Windows will start it after you run windows/install.ps1."
