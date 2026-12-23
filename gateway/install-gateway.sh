#!/usr/bin/env bash
# 安装可选的网关模式：让局域网设备只把网关设为 Ubuntu 就能透明走代理。
# 用法: sudo bash gateway/install-gateway.sh
# 前提：已运行过 ../install.sh（~/.config/ur-lan-proxy 下已有 config.json 和规则集）。
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo 'please run with sudo / as root' >&2
  exit 1
fi

SRC="$(cd "$(dirname "$0")" && pwd)"
PROXY_USER="${SUDO_USER:-root}"
PROXY_HOME="$(getent passwd "$PROXY_USER" | cut -d: -f6)"
UCONF="$PROXY_HOME/.config/ur-lan-proxy/install.conf"

ask() { local prompt="$1" def="${2:-}" __var="$3" ans=""; read -rp "$prompt [$def]: " ans; printf -v "$__var" '%s' "${ans:-$def}"; }

DEF_LAN="$(sed -n 's/^LAN_CIDR="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$UCONF" 2>/dev/null | head -1)"
DEF_IF1="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}')"

ask '局域网网段 (CIDR)' "${DEF_LAN:-192.168.1.0/24}" LAN_CIDR
ask '有线局域网接口（主）' "${DEF_IF1}" IF1
ask '第二局域网接口（可留空回车跳过）' '' IF2

if [ ! -f "$PROXY_HOME/.config/ur-lan-proxy/config.json" ]; then
  echo "缺少 $PROXY_HOME/.config/ur-lan-proxy/config.json；请先运行 install.sh" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 从当前 sing-box 配置里读出上游 host/port，渲染网关配置（不打印令牌）
python3 - "$PROXY_HOME/.config/ur-lan-proxy/config.json" "$SRC/gateway-config.template.json" "$LAN_CIDR" "$TMP/gateway-config.json" <<'PY'
import json, sys
src, tpl, cidr, dst = sys.argv[1:5]
cfg = json.load(open(src))
out = next(o for o in cfg['outbounds'] if o.get('tag') == 'ur-out')
t = open(tpl).read().replace('__SERVER__', out['server']).replace('__SERVER_PORT__', str(out['server_port'])).replace('__LAN_CIDR__', cidr)
json.loads(t)
open(dst, 'w').write(t)
PY

# 持久化转发设置（回复包从 urtun0 进来时需要 loose rp_filter）
cat >/etc/sysctl.d/99-ur-gateway.conf <<'EOF'
net.ipv4.ip_forward=1
net.ipv4.conf.all.rp_filter=2
EOF
sysctl -q -p /etc/sysctl.d/99-ur-gateway.conf || true

install -d -m 755 /etc/ur-gateway /etc/ur-gateway/rule-sets /usr/local/lib/ur-gateway
install -m 600 "$TMP/gateway-config.json" /etc/ur-gateway/config.json
PROXY_RS="$PROXY_HOME/.config/ur-lan-proxy/rule-sets"
install -m 644 "$PROXY_RS/geosite-cn.srs" "$PROXY_RS/geoip-cn.srs" /etc/ur-gateway/rule-sets/

SING_BOX="/usr/bin/sing-box"
[ -x "$SING_BOX" ] || SING_BOX="$(command -v sing-box)"

# custom-cn：优先复制 proxy home 已编译的 .srs；缺失时尝试从 custom-cn.json 编译（缺源则创建默认空源）
CUSTOM_SRC="$PROXY_RS/custom-cn.json"
CUSTOM_SRS="$PROXY_RS/custom-cn.srs"
if [ -f "$CUSTOM_SRS" ]; then
  install -m 644 "$CUSTOM_SRS" /etc/ur-gateway/rule-sets/custom-cn.srs
else
  if [ ! -f "$CUSTOM_SRC" ]; then
    mkdir -p "$PROXY_RS"
    cat >"$CUSTOM_SRC" <<'EOF'
{
  "version": 1,
  "rules": []
}
EOF
    chown "$PROXY_USER": "$CUSTOM_SRC" 2>/dev/null || true
    echo "已在 $CUSTOM_SRC 创建默认空 custom-cn 源文件" >&2
  fi
  if ! "$SING_BOX" rule-set compile "$CUSTOM_SRC" -o "$TMP/custom-cn.srs" >/dev/null 2>&1 || [ ! -s "$TMP/custom-cn.srs" ]; then
    echo "错误：无法编译 $CUSTOM_SRC 为 custom-cn.srs，请检查该文件格式" >&2
    exit 1
  fi
  install -m 644 "$TMP/custom-cn.srs" /etc/ur-gateway/rule-sets/custom-cn.srs
fi

install -m 755 "$SRC/route-up.sh" /usr/local/lib/ur-gateway/route-up.sh
install -m 755 "$SRC/route-down.sh" /usr/local/lib/ur-gateway/route-down.sh
cat >/etc/ur-gateway/route.conf <<EOF
IF1="$IF1"
IF2="$IF2"
LAN="$LAN_CIDR"
EOF
chmod 600 /etc/ur-gateway/route.conf

"$SING_BOX" check -c /etc/ur-gateway/config.json

cat >/etc/systemd/system/ur-gateway.service <<EOF
[Unit]
Description=URnetwork LAN gateway (sing-box TUN -> hosted HTTPS proxy)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$SING_BOX run -c /etc/ur-gateway/config.json
ExecStartPost=/usr/local/lib/ur-gateway/route-up.sh
ExecStopPost=/usr/local/lib/ur-gateway/route-down.sh
Restart=on-failure
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable ur-gateway.service
systemctl restart ur-gateway.service
sleep 2

echo '=== status'
systemctl --no-pager --full status ur-gateway.service | head -25 || true
echo '=== urtun0'
ip -br link show urtun0 || true
echo '=== ip rule (pref 2000/2001)'
ip -4 rule show | grep -E '^200[01]:' || true
echo '=== table 100'
ip route show table 100 || true
echo '=== journal (last 15)'
journalctl -u ur-gateway.service -n 15 --no-pager || true
