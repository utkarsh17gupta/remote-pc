#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

[ "$(id -u)" = 0 ] || { echo "Run this with sudo."; exit 1; }
command -v tailscale >/dev/null || { echo "Install Tailscale first (step 1 in the guide)."; exit 1; }
tailscale ip -4 >/dev/null || { echo "Tailscale is not signed in. Run: sudo tailscale up"; exit 1; }

id pcswitch >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin pcswitch
if getent group gpio >/dev/null; then usermod -aG gpio pcswitch; fi
install -d -m 755 /opt/pcswitch
install -m 644 pcswitch.py page.html screen.html /opt/pcswitch/

novnc=1.7.0
novnc_sum=32689f18d6abe96bc6530828a6bd0b9ae33bda07c083a6575ed255b5a8f2e903
if [ "$(cat /opt/pcswitch/novnc/version.txt 2>/dev/null)" != "$novnc" ]; then
  work=$(mktemp -d)
  curl -fsSL "https://registry.npmjs.org/@novnc/novnc/-/novnc-$novnc.tgz" -o "$work/novnc.tgz"
  echo "$novnc_sum  $work/novnc.tgz" | sha256sum --check --quiet
  tar -xzf "$work/novnc.tgz" -C "$work" --no-same-owner package/core package/vendor package/LICENSE.txt
  rm -rf /opt/pcswitch/novnc
  mv "$work/package" /opt/pcswitch/novnc
  chmod -R u=rwX,go=rX /opt/pcswitch/novnc
  echo "$novnc" > /opt/pcswitch/novnc/version.txt
  rm -rf "$work"
fi
install -d -m 750 -o root -g pcswitch /etc/pcswitch

read -r lan_ip broadcast < <(python3 - <<'PY'
import json, subprocess
route = json.loads(subprocess.check_output(["ip", "-j", "-4", "route", "show", "default"]))[0]
address = json.loads(subprocess.check_output(["ip", "-j", "-4", "addr", "show", "dev", route["dev"]]))[0]
info = next(a for a in address["addr_info"] if a["family"] == "inet")
print(info["local"], info.get("broadcast", "255.255.255.255"))
PY
)

new_setup=
if [ ! -f /etc/pcswitch/config.json ]; then
  new_setup=1
  echo "Choose the password for the web page."
  hash=$(python3 pcswitch.py --hash-password)
  HASH="$hash" BROADCAST="$broadcast" python3 - <<'PY'
import json, os, secrets
config = {
    "password_hash": os.environ["HASH"],
    "key": secrets.token_hex(32),
    "power_method": "wol",
    "off_mode": "shutdown",
    "broadcasts": sorted({"255.255.255.255", os.environ["BROADCAST"]}),
    "gpio_pin": 17,
}
os.umask(0o077)
with open("/etc/pcswitch/config.json", "w") as file:
    json.dump(config, file, indent=2)
PY
fi
chown root:pcswitch /etc/pcswitch/config.json
chmod 640 /etc/pcswitch/config.json

install -m 644 pcswitch.service /etc/systemd/system/pcswitch.service
systemctl daemon-reload
systemctl enable pcswitch
systemctl restart pcswitch

echo
echo "Turning on the private HTTPS address. If Tailscale prints a link, open it and approve."
tailscale serve --bg 8080

if [ -z "$new_setup" ]; then
  echo
  echo "Updated. Your password and key are unchanged."
  exit 0
fi

key=$(python3 -c 'import json; print(json.load(open("/etc/pcswitch/config.json"))["key"])')
echo
echo "Done. You need these two values on the PC:"
echo "  Pi address: $lan_ip"
echo "  Key:        $key"
echo
echo "The page for your phone is the https:// address shown above (or run: tailscale serve status)."
