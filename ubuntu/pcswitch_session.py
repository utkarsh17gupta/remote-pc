#!/usr/bin/env python3
"""Runs inside WSL Ubuntu. Starts start-remote-control.sh, restarts it if Claude
Remote Control goes away, and tells the Pi how it is going. It never exits,
which also stops Windows from shutting WSL down."""
import hashlib
import hmac
import json
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

CONFIG = Path.home() / ".config/pcswitch/config.json"
LOG = Path.home() / ".local/state/pcswitch/start-remote-control.log"
BEAT_SECONDS = 15
RETRY_SECONDS = 60   # Time the script gets to bring Claude up before another try.
RC_WORDS = {"remote-control", "rc", "--remote-control", "--rc"}


def is_remote_control(argv):
    program = argv[:2]  # "claude ..." or "node /path/to/claude ..."
    named = any(Path(part).name == "claude" or "/claude-code/" in part for part in program)
    return named and any(part in RC_WORDS for part in argv[1:])


def count_remote_control(proc=Path("/proc")):
    count = 0
    for entry in proc.iterdir():
        if entry.name.isdigit():
            try:
                raw = (entry / "cmdline").read_bytes()
            except OSError:
                continue
            count += is_remote_control(raw.decode(errors="replace").rstrip("\0").split("\0"))
    return count


def beat(config, claude):
    path = "/pc/ubuntu"
    body = json.dumps({"claude": claude}).encode()
    signature = hmac.new(config["key"].encode(), path.encode() + b"\n" + body, hashlib.sha256).hexdigest()
    request = urllib.request.Request(f"http://{config['pi']}:8081{path}", body, {"X-Signature": signature})
    # No proxies: the Pi is on the home network.
    urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=5).close()


def main():
    config = json.loads(CONFIG.read_text())
    LOG.parent.mkdir(parents=True, exist_ok=True)
    script, last_start = None, None
    while True:
        claude = count_remote_control()
        script_running = script is not None and script.poll() is None
        waited = last_start is None or time.monotonic() - last_start >= RETRY_SECONDS
        if not claude and not script_running and waited:
            with LOG.open("a") as log:
                log.write(f"\n--- {time.strftime('%F %T')} starting {config['script']}\n")
                log.flush()
                # A login shell, so PATH includes ~/.local/bin and the like.
                script = subprocess.Popen(["bash", "-lc", 'exec "$0"', config["script"]],
                                          stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                          cwd=Path.home(), start_new_session=True)
            last_start = time.monotonic()
        try:
            beat(config, claude)
        except OSError as error:
            print(f"could not reach the Pi: {error}", file=sys.stderr, flush=True)
        time.sleep(BEAT_SECONDS)


if __name__ == "__main__":
    main()
