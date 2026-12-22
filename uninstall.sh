#!/usr/bin/env bash
# 停止并移除 ur-lan-proxy 的用户级 systemd unit。
# 默认保留 ~/.config/ur-lan-proxy 下的配置与令牌；加 --purge 才删除（会再次确认）。
set -euo pipefail

BASE="$HOME/.config/ur-lan-proxy"
UNIT_DIR="$HOME/.config/systemd/user"

systemctl --user disable --now ur-lan-proxy.service ur-ruleset-update.timer ur-exit-watch.timer 2>/dev/null || true
rm -f "$UNIT_DIR/ur-lan-proxy.service" \
      "$UNIT_DIR/ur-ruleset-update.service" "$UNIT_DIR/ur-ruleset-update.timer" \
      "$UNIT_DIR/ur-exit-watch.service" "$UNIT_DIR/ur-exit-watch.timer"
systemctl --user daemon-reload 2>/dev/null || true
echo "已停止并移除用户级 unit；配置与规则集仍保留在 $BASE"

if [ "${1:-}" = '--purge' ]; then
  read -rp "确认删除整个 $BASE（含 API key、代理令牌、规则集）？[y/N]: " ans
  case "$ans" in
    y|Y) rm -rf "$BASE"; echo "已删除 $BASE" ;;
    *) echo '已保留' ;;
  esac
fi
