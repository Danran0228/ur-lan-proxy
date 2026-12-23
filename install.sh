#!/usr/bin/env bash
# ur-lan-proxy 交互式安装脚本（Ubuntu 服务端）
# 所有必填参数在运行时由人工输入；项目文件里不含令牌、个人 IP 或端口。
# 用法: ./install.sh
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE="$HOME/.config/ur-lan-proxy"
UNIT_DIR="$HOME/.config/systemd/user"

say() { printf '%s\n' "$*"; }

ask() { # ask <提示> <默认值> <变量名>
  local prompt="$1" def="${2:-}" __var="$3" ans=""
  if [ -n "$def" ]; then
    read -rp "$prompt [$def]: " ans
  else
    read -rp "$prompt: " ans
  fi
  ans="${ans:-$def}"
  printf -v "$__var" '%s' "$ans"
}

ask_yn() { # ask_yn <提示> <默认 y|n>
  local prompt="$1" def="${2:-n}" ans hint
  if [ "$def" = y ]; then hint='Y/n'; else hint='y/N'; fi
  read -rp "$prompt [$hint]: " ans
  ans="${ans:-$def}"
  case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

detect_ip() {
  ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}'
}

detect_cidr() {
  case "$1" in
    *.*.*.*) printf '%s.0/24\n' "${1%.*}" ;;
    *) printf '\n' ;;
  esac
}

is_cidr() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]]
}

# ---------- 1. 收集参数（人工输入） ----------
say '=== ur-lan-proxy 安装：请按提示输入本机参数 ==='

DEFAULT_IP="$(detect_ip || true)"
ask 'Ubuntu 本机局域网 IPv4（局域网设备将用它连接代理）' "$DEFAULT_IP" LAN_IP
[ -n "$LAN_IP" ] || { echo '必须输入局域网 IP' >&2; exit 1; }

DEFAULT_CIDR="$(detect_cidr "$LAN_IP")"
ask '允许访问代理的局域网网段（CIDR）' "$DEFAULT_CIDR" LAN_CIDR
is_cidr "$LAN_CIDR" || { echo "网段格式不对（应类似 192.168.1.0/24）：$LAN_CIDR" >&2; exit 1; }

ask '代理监听端口' '7890' PORT
if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "端口无效：$PORT" >&2; exit 1
fi

SING_BOX="$(command -v sing-box || true)"
[ -n "$SING_BOX" ] || SING_BOX='/usr/bin/sing-box'
if [ ! -x "$SING_BOX" ]; then
  echo "找不到可执行的 sing-box（需要 >= 1.14，推荐 1.14.x；支持 rule-set/route 语法）；请先安装后重试。" >&2
  exit 1
fi

# 校验 sing-box 版本：可执行且可解析，要求 >= 1.14（推荐 1.14.x，其余仅提示未验证）
SB_VER="$("$SING_BOX" version 2>/dev/null | awk 'NR==1 { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+/) { print $i; exit } }')"
SB_MAJ="${SB_VER%%.*}"
SB_MIN_REST="${SB_VER#*.}"
SB_MIN="${SB_MIN_REST%%.*}"
SB_MIN="${SB_MIN%%[!0-9]*}"
if ! [[ "$SB_MAJ" =~ ^[0-9]+$ && "$SB_MIN" =~ ^[0-9]+$ ]]; then
  echo "无法识别 sing-box 版本（需要 >= 1.14，推荐 1.14.x）：$SING_BOX；请确认可执行后重试。" >&2
  exit 1
fi
if [ "$SB_MAJ" -lt 1 ] || { [ "$SB_MAJ" -eq 1 ] && [ "$SB_MIN" -lt 14 ]; }; then
  echo "sing-box 版本过低：$SB_VER（需要 >= 1.14，推荐 1.14.x）；请升级后重试。" >&2
  exit 1
fi
if [ "$SB_MAJ" -ne 1 ] || [ "$SB_MIN" -ne 14 ]; then
  echo "提示：检测到 sing-box 版本 $SB_VER，非 1.14.x（未经验证）；如遇配置语法/行为问题请改用 1.14.x。" >&2
fi

mkdir -p "$BASE"
chmod 700 "$BASE"

API_KEY=""
if [ -s "$BASE/api-key.txt" ]; then
  if ask_yn '检测到已有 api-key.txt，继续使用？' y; then
    API_KEY="$(tr -d '\r\n' < "$BASE/api-key.txt")"
  fi
fi
if [ -z "$API_KEY" ]; then
  read -rsp 'URnetwork 长期 API key（urn_...，输入不回显）: ' API_KEY; echo
fi
if [ -z "$API_KEY" ]; then
  ask_yn '未输入 API key：仍继续安装（不生成 config.json，稍后可手动补）？' n || exit 1
fi

ask '出口优选候选位置（逗号分隔，可选 JP,KR,TW,SG）' 'JP,KR,TW,SG' SELECT_COUNTRIES

# ---------- 2. 安装脚本、模板与 unit ----------
say '--- 写入脚本、模板与 systemd 用户级 unit'
install -d -m 700 "$BASE" "$BASE/rule-sets" "$UNIT_DIR"
install -m 700 "$SRC/scripts/update-rulesets.sh" "$BASE/update-rulesets.sh"
install -m 700 "$SRC/scripts/select-exit.py" "$BASE/select-exit.py"
install -m 700 "$SRC/scripts/custom-cn.py" "$BASE/custom-cn.py"
install -m 700 "$SRC/scripts/auto-exit.py" "$BASE/auto-exit.py"
install -m 700 "$SRC/scripts/pin-exit.py" "$BASE/pin-exit.py"
install -m 700 "$SRC/scripts/urproxy.sh" "$BASE/urproxy.sh"
install -m 600 "$SRC/templates/config.template.json" "$BASE/config.template.json"
if [ ! -f "$BASE/rule-sets/custom-cn.json" ]; then
  install -m 644 "$SRC/templates/custom-cn.template.json" "$BASE/rule-sets/custom-cn.json"
fi
for u in ur-lan-proxy.service ur-ruleset-update.service ur-ruleset-update.timer ur-exit-watch.service ur-exit-watch.timer; do
  install -m 644 "$SRC/templates/$u" "$UNIT_DIR/$u"
done

python3 - "$BASE/config.template.json" "$PORT" "$LAN_CIDR" "$BASE" <<'PY'
import json, sys
p, port, cidr, base = sys.argv[1:5]
t = open(p, encoding='utf-8').read()
t = t.replace('__PORT__', port).replace('__LAN_CIDR__', cidr).replace('__BASE__', base)
json.loads(t.replace('__SERVER__', 'example.com').replace('__SERVER_PORT__', '443'))
open(p, 'w', encoding='utf-8').write(t)
PY

cat > "$BASE/install.conf" <<EOF
LAN_IP="$LAN_IP"
LAN_CIDR="$LAN_CIDR"
PORT="$PORT"
SING_BOX="$SING_BOX"
SELECT_COUNTRIES="$SELECT_COUNTRIES"
EOF
chmod 600 "$BASE/install.conf"

if [ -n "$API_KEY" ]; then
  printf '%s\n' "$API_KEY" > "$BASE/api-key.txt"
  chmod 600 "$BASE/api-key.txt"
fi

# ---------- 3. 本机 urproxy 开关 ----------
if grep -q 'ur-lan-proxy 本机代理开关' "$HOME/.bashrc" 2>/dev/null; then
  say '~/.bashrc 已有 ur-lan-proxy 开关配置，跳过追加'
elif ask_yn '把 urproxy 开关函数加入 ~/.bashrc？' y; then
  cp -a "$HOME/.bashrc" "$HOME/.bashrc.bak-urproxy-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  cat >> "$HOME/.bashrc" <<'EOF'

# ur-lan-proxy 本机代理开关
[ -f "$HOME/.config/ur-lan-proxy/urproxy.sh" ] && . "$HOME/.config/ur-lan-proxy/urproxy.sh"
EOF
  say '已追加到 ~/.bashrc（新终端生效，或先执行 source ~/.bashrc）'
fi

# ---------- 4. 规则集（首次安装） ----------
if [ ! -s "$BASE/rule-sets/geosite-cn.srs" ] || [ ! -s "$BASE/rule-sets/geoip-cn.srs" ] || [ ! -s "$BASE/rule-sets/custom-cn.json" ]; then
  say '首次安装：下载并编译 CN 分流规则集（需要访问 GitHub API/镜像，可能要 1-2 分钟）...'
  "$BASE/update-rulesets.sh" || say "警告：规则集下载失败，可稍后手动运行 $BASE/update-rulesets.sh"
fi

# ---------- 5. 出口优选与钉住 ----------
HAVE_CONFIG=0
[ -f "$BASE/config.json" ] && HAVE_CONFIG=1
if [ -n "$API_KEY" ]; then
  if ask_yn '现在运行出口优选并钉住最佳固定出口？（免费档 1 个 active proxy；耗时数分钟，期间服务会短暂中断）' y; then
    python3 "$BASE/select-exit.py" --countries "$SELECT_COUNTRIES" --pace 13 || say '优选脚本失败，继续后续步骤'
    if python3 "$BASE/pin-exit.py"; then HAVE_CONFIG=1; fi
  fi
fi

# ---------- 6. 服务与定时器 ----------
systemctl --user daemon-reload
if [ "$HAVE_CONFIG" = 1 ]; then
  systemctl --user enable --now ur-lan-proxy.service || true
  systemctl --user is-active --quiet ur-lan-proxy.service && say 'ur-lan-proxy.service 已启动' || say '警告：ur-lan-proxy.service 未处于 active，请查看 journalctl --user -u ur-lan-proxy.service'
else
  say "尚未生成 config.json：请先运行 python3 $BASE/pin-exit.py（或重新运行 install.sh 并选择出口优选），再 systemctl --user enable --now ur-lan-proxy.service"
fi
systemctl --user enable --now ur-ruleset-update.timer ur-exit-watch.timer || true

# ---------- 7. 可选：linger 与 ufw ----------
if command -v loginctl >/dev/null 2>&1; then
  if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || true)" != 'yes' ]; then
    if ask_yn '开启开机自启（需要 sudo loginctl enable-linger）？' y; then
      sudo loginctl enable-linger "$USER" || say '命令失败，可稍后手动执行：sudo loginctl enable-linger "$USER"'
    fi
  fi
fi

if command -v ufw >/dev/null 2>&1; then
  if ask_yn "用 sudo ufw 放行 ${LAN_CIDR} → ${PORT}/tcp？（ufw 未启用可跳过）" n; then
    sudo ufw allow from "$LAN_CIDR" to any port "$PORT" proto tcp comment 'URnetwork LAN proxy' || say 'ufw 命令失败（可能缺少 sudo 权限或 ufw 未安装）'
  fi
fi

# ---------- 8. 汇总 ----------
say ''
say '=== 安装完成 ==='
say "配置文件目录：$BASE"
say "局域网设备代理：${LAN_IP}:${PORT}（HTTP/SOCKS，无认证；仅允许来源 $LAN_CIDR）"
say "Ubuntu 本机开关：urproxy on | off | status（当前终端先 source ~/.bashrc）"
say "Windows 端点：把项目 windows/ 目录拷到 Windows，运行 urproxy on 按提示输入 ${LAN_IP} 与 ${PORT}"
say "管理命令：systemctl --user status ur-lan-proxy.service；journalctl --user -u ur-lan-proxy.service -n 50 --no-pager"
say "探测日志：tail -f $BASE/auto-exit.log（auto-exit.py 默认 dry-run，不改配置）"
