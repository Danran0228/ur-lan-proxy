#!/usr/bin/env bash
# Remove the URnetwork LAN gateway. Usage: sudo bash ~/.config/ur-lan-proxy/uninstall-gateway.sh
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "please run with sudo / as root" >&2
  exit 1
fi

systemctl disable --now ur-gateway.service 2>/dev/null || true
rm -f /etc/systemd/system/ur-gateway.service
rm -rf /etc/ur-gateway /usr/local/lib/ur-gateway
rm -f /etc/sysctl.d/99-ur-gateway.conf
systemctl daemon-reload

# Safety: make sure no leftover policy rules/routes remain
while ip rule del pref 2000 2>/dev/null; do :; done
while ip rule del pref 2001 2>/dev/null; do :; done
ip route flush table 100 2>/dev/null || true

echo "uninstalled"
