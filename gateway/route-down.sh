#!/usr/bin/env bash
set -u

PREF1=2000
PREF2=2001
TABLE=100

while ip rule del pref "$PREF1" 2>/dev/null; do :; done
while ip rule del pref "$PREF2" 2>/dev/null; do :; done
ip route flush table "$TABLE" 2>/dev/null || true
echo "route-down: ok"
