#!/usr/bin/env bash
# 更新 ur-lan-proxy 使用的 CN 分流规则集（geosite-cn.srs / geoip-cn.srs），并校验自定义规则集 custom-cn.json。
# 通过镜像下载 SagerNet release 数据库，校验 sha256，用 sing-box 导出并编译，
# 校验配置（失败回滚）后重启服务。首次安装时（还没有 config.json）只写入规则集。
set -euo pipefail

BASE="${UR_LAN_PROXY_DIR:-$HOME/.config/ur-lan-proxy}"
RS="$BASE/rule-sets"
LOG="$BASE/update-rulesets.log"
SING_BOX="${SING_BOX:-/usr/bin/sing-box}"

if [ -r "$BASE/install.conf" ]; then
  _sb="$(sed -n 's/^SING_BOX="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$BASE/install.conf" | head -1)"
  [ -n "$_sb" ] && SING_BOX="$_sb"
fi
if [ ! -x "$SING_BOX" ] && command -v sing-box >/dev/null 2>&1; then
  SING_BOX="$(command -v sing-box)"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$RS"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG"; }

fetch() { # fetch <out> <github-url>
  local out="$1" url="$2" m
  for m in "https://ghproxy.net/$url" "https://gh-proxy.com/$url" "$url"; do
    if curl -fsSL -m 60 -o "$out" "$m" 2>/dev/null; then return 0; fi
  done
  return 1
}

# build_rule_set <repo> <asset> <category> <kind> <out-name>；输出编译后的 .srs 路径
build_rule_set() {
  local repo="$1" asset="$2" category="$3" kind="$4" outname="$5"
  local rel tag base
  rel=$(curl -fsSL -m 30 "https://api.github.com/repos/SagerNet/$repo/releases/latest") || return 1
  tag=$(printf '%s' "$rel" | python3 -c 'import sys,json;print(json.load(sys.stdin)["tag_name"])') || return 1
  base="https://github.com/SagerNet/$repo/releases/download/$tag"
  fetch "$WORK/$asset" "$base/$asset" || return 1
  fetch "$WORK/$asset.sha256sum" "$base/$asset.sha256sum" || return 1
  ( cd "$WORK" && sha256sum -c "$asset.sha256sum" ) >/dev/null 2>&1 || return 1
  if [ "$kind" = geosite ]; then
    "$SING_BOX" geosite -f "$WORK/$asset" export "$category" -o "$WORK/$outname.json" >/dev/null
  else
    "$SING_BOX" geoip -f "$WORK/$asset" export "$category" -o "$WORK/$outname.json" >/dev/null
  fi
  "$SING_BOX" rule-set compile "$WORK/$outname.json" -o "$WORK/$outname.srs" >/dev/null
  printf '%s\n' "$WORK/$outname.srs"
}

# 自定义规则集源文件：不存在时创建默认空集合；不覆盖用户已有文件
CUSTOM_SRC="$RS/custom-cn.json"
if [ ! -f "$CUSTOM_SRC" ]; then
  cat >"$CUSTOM_SRC" <<'EOF'
{
  "version": 1,
  "rules": []
}
EOF
  log "custom-cn.json not found; created default empty rule-set"
fi

# 自定义规则集使用 source 模式：更新官方规则集前先校验源文件合法性；编译输出仅用于校验并丢弃
if ! "$SING_BOX" rule-set compile "$CUSTOM_SRC" -o "$WORK/custom-cn-check.srs" >/dev/null 2>&1; then
  log "FAIL custom-cn source invalid (kept old)"
  exit 1
fi

GS=$(build_rule_set sing-geosite geosite-cn.db geolocation-cn geosite geosite-cn) || { log "FAIL geosite-cn update (kept old)"; exit 1; }
GP=$(build_rule_set sing-geoip geoip-cn.db cn geoip geoip-cn) || { log "FAIL geoip-cn update (kept old)"; exit 1; }

HAVE_OLD=1
if [ ! -f "$RS/geosite-cn.srs" ] || [ ! -f "$RS/geoip-cn.srs" ]; then HAVE_OLD=0; fi
if [ "$HAVE_OLD" = 1 ]; then
  cp -a "$RS/geosite-cn.srs" "$WORK/old-geosite-cn.srs"
  cp -a "$RS/geoip-cn.srs" "$WORK/old-geoip-cn.srs"
fi

# 替换；有配置时校验并在失败时回滚（仅官方规则集）
install -m 644 "$GS" "$RS/geosite-cn.srs"
install -m 644 "$GP" "$RS/geoip-cn.srs"

rollback() {
  if [ "$HAVE_OLD" = 1 ]; then
    install -m 644 "$WORK/old-geosite-cn.srs" "$RS/geosite-cn.srs"
    install -m 644 "$WORK/old-geoip-cn.srs" "$RS/geoip-cn.srs"
  else
    rm -f "$RS/geosite-cn.srs" "$RS/geoip-cn.srs"
  fi
  if [ "$HAVE_OLD" = 1 ]; then
    log "FAIL $1; rolled back"
  else
    log "FAIL $1; removed partial rule-sets"
  fi
  exit 1
}

if [ -f "$BASE/config.json" ]; then
  "$SING_BOX" check -c "$BASE/config.json" >/dev/null 2>&1 || rollback "sing-box check after update"
  if systemctl --user list-unit-files ur-lan-proxy.service >/dev/null 2>&1; then
    systemctl --user restart ur-lan-proxy.service
    systemctl --user is-active --quiet ur-lan-proxy.service || rollback "service not active after restart"
  fi
fi

log "OK geosite-cn=$(stat -c %s "$RS/geosite-cn.srs") geoip-cn=$(stat -c %s "$RS/geoip-cn.srs") custom-cn=source"
