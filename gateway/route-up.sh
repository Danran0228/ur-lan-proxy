#!/usr/bin/env bash
# URnetwork LAN 网关：把局域网转发流量导入 sing-box TUN（urtun0）。
# 本机主动发起的流量仍走原默认路由（ip rule 只匹配 iif 局域网接口）。
set -euo pipefail

TUN="urtun0"
TABLE=100
PREF1=2000
PREF2=2001
IF1=""
IF2=""
LAN=""

if [ -r /etc/ur-gateway/route.conf ]; then
  # shellcheck disable=SC1091
  . /etc/ur-gateway/route.conf
fi
[ -n "$IF1" ] && [ -n "$LAN" ] || { echo "route-up: /etc/ur-gateway/route.conf 缺少 IF1 或 LAN" >&2; exit 1; }

for _ in $(seq 1 100); do
  ip link show dev "$TUN" >/dev/null 2>&1 && break
  sleep 0.2
done
ip link show dev "$TUN" >/dev/null 2>&1 || { echo "route-up: $TUN not found" >&2; exit 1; }

# 清理上次状态（幂等）
while ip rule del pref "$PREF1" 2>/dev/null; do :; done
while ip rule del pref "$PREF2" 2>/dev/null; do :; done
ip route flush table "$TABLE" 2>/dev/null || true

# 默认走 TUN；局域网直连保持 on-link（有线接口优先）
ip route add default dev "$TUN" table "$TABLE"
ip route add "$LAN" dev "$IF1" scope link metric 100 table "$TABLE"
ip rule add pref "$PREF1" iif "$IF1" lookup "$TABLE"

if [ -n "$IF2" ] && ip link show dev "$IF2" >/dev/null 2>&1; then
  ip route add "$LAN" dev "$IF2" scope link metric 200 table "$TABLE"
  ip rule add pref "$PREF2" iif "$IF2" lookup "$TABLE"
fi

# 私有/其他目的地：回落到 main 表（Docker 网桥、tailnet 等）
for net in 10.0.0.0/8 100.64.0.0/10 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16; do
  ip route add throw "$net" table "$TABLE"
done
# 广播/多播不送进隧道
ip route add unreachable 224.0.0.0/4 table "$TABLE"
ip route add unreachable 255.255.255.255/32 table "$TABLE"

echo "route-up: ok"
