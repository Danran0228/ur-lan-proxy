#!/usr/bin/env bash
# ur-lan-proxy 本机代理开关（Ubuntu 终端 + GNOME 系统代理）
# 由 install.sh 安装到 ~/.config/ur-lan-proxy/urproxy.sh，并在 ~/.bashrc 中 source。
# 端口与局域网网段来自安装时人工输入的 ~/.config/ur-lan-proxy/install.conf。
#
# 用法: urproxy on | off | status

urproxy_conf_value() {
  local conf="${UR_LAN_PROXY_DIR:-$HOME/.config/ur-lan-proxy}/install.conf" key="$1" def="${2:-}"
  local v=""
  if [ -r "$conf" ]; then
    v="$(sed -n "s/^${key}=\"\\{0,1\\}\\([^\"]*\\)\"\\{0,1\\}$/\\1/p" "$conf" | head -1)"
  fi
  printf '%s' "${v:-$def}"
}

urproxy() {
  local proxy_addr="127.0.0.1"
  local proxy_port proxy_url lan_cidr no_proxy_list env_proxy gui_mode
  proxy_port="$(urproxy_conf_value PORT 7890)"
  lan_cidr="$(urproxy_conf_value LAN_CIDR '')"
  proxy_url="http://${proxy_addr}:${proxy_port}"
  no_proxy_list="localhost,127.0.0.1,::1,.local"
  [ -n "$lan_cidr" ] && no_proxy_list="${no_proxy_list},${lan_cidr}"
  no_proxy_list="${no_proxy_list},10.0.0.0/8,172.16.0.0/12,100.64.0.0/10,169.254.0.0/16"

  case "${1:-status}" in
    on)
      if ! systemctl --user is-active --quiet ur-lan-proxy.service 2>/dev/null; then
        echo "警告：ur-lan-proxy.service 未运行，代理可能不通" >&2
      fi
      export http_proxy="$proxy_url" https_proxy="$proxy_url" HTTP_PROXY="$proxy_url" HTTPS_PROXY="$proxy_url"
      export no_proxy="$no_proxy_list" NO_PROXY="$no_proxy_list"
      if command -v gsettings >/dev/null 2>&1; then
        gsettings set org.gnome.system.proxy.http host "$proxy_addr" 2>/dev/null
        gsettings set org.gnome.system.proxy.http port "$proxy_port" 2>/dev/null
        gsettings set org.gnome.system.proxy.https host "$proxy_addr" 2>/dev/null
        gsettings set org.gnome.system.proxy.https port "$proxy_port" 2>/dev/null
        gsettings set org.gnome.system.proxy.socks host "$proxy_addr" 2>/dev/null
        gsettings set org.gnome.system.proxy.socks port "$proxy_port" 2>/dev/null
        gsettings set org.gnome.system.proxy ignore-hosts "['localhost', '127.0.0.0/8', '::1', '.local', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '100.64.0.0/10', '169.254.0.0/16']" 2>/dev/null
        gsettings set org.gnome.system.proxy mode 'manual' 2>/dev/null
      fi
      echo "本机代理已开启：$proxy_url（当前终端环境 + GNOME 系统代理）"
      ;;
    off)
      unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY
      if command -v gsettings >/dev/null 2>&1; then
        gsettings set org.gnome.system.proxy mode 'none' 2>/dev/null
      fi
      echo "本机代理已关闭"
      ;;
    status)
      env_proxy="${https_proxy:-${HTTPS_PROXY:-${http_proxy:-${HTTP_PROXY:-}}}}"
      gui_mode="不可用"
      if command -v gsettings >/dev/null 2>&1; then
        gui_mode="$(gsettings get org.gnome.system.proxy mode 2>/dev/null)"
      fi
      echo "终端环境代理：${env_proxy:-未开启}"
      echo "GNOME 系统代理：$gui_mode"
      if systemctl --user is-active --quiet ur-lan-proxy.service 2>/dev/null; then
        echo "ur-lan-proxy.service：active"
      else
        echo "ur-lan-proxy.service：未运行"
      fi
      ;;
    *)
      echo "用法: urproxy on | off | status" >&2
      return 2
      ;;
  esac
}
