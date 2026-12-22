# ur-lan-proxy

在 Ubuntu（或 **Windows 独立版**）上运行一个 **HTTP/SOCKS 局域网代理**（sing-box），上游是 **URnetwork** 固定出口；
局域网内的手机、平板、Windows、macOS 等设备手动把代理指向它即可。CN 域名/IP 直连（不耗 UR 流量），其余走非 CN 出口。

- 所有参数（局域网 IP、允许网段、端口、URnetwork API key、候选位置等）都在**安装时人工输入**，不写死在代码里；
- 仓库内**不含任何令牌、API key 或运行配置**（运行时文件见 `.gitignore`）；
- Ubuntu 本机与 Windows 独立版（PowerShell 5.1，无需 Python）各带一个 `urproxy on|off|status|set` 开关；
  Windows 还可作为远程客户端指向另一台服务器；Windows 独立版不注册开机自启/服务/计划任务。

## 架构

```
局域网设备（iPhone / iPad / Android / Windows / macOS / Linux …）
   │  手动 HTTP/SOCKS 代理 <服务器IP>:<PORT>
   ▼
Ubuntu / Windows 独立版  <PORT>（sing-box mixed 入站；来源白名单 127.0.0.1 + <LAN-CIDR>，其余 reject）
   ├─ 私有 IP / 100.64.0.0/10 / geosite-cn / geoip-cn → direct（宽带直连，不耗 UR 流量）
   └─ 其他 → HTTP outbound + TLS → URnetwork 固定出口（API 钉住的 provider）→ 目标
```

- 免费档 URnetwork：30 GiB/天（UTC 00:00 重置），1 个 active proxy。
- 规则集 `geosite-cn.srs` / `geoip-cn.srs` 每日自动更新（sha256 校验，失败回滚）。
- 需要额外直连的域名：在 `config.json` 的 `route.rules` 里、`geosite-cn` 规则之前加一条 `{"domain_suffix": ["example.com"], "action": "route", "outbound": "direct"}` 即可。
- `auto-exit.py` 每 2 分钟探测出口健康（**默认 dry-run，只记日志不切换**）；`--apply` 需手动开启。
- **Windows 独立版**（可选）：同一套 sing-box 配置、规则集、优选/钉住、出口探测逻辑用 PowerShell 5.1 实现，直接在 Windows 上运行服务端并可通过 `urproxy share on|off` 开关局域网共享；详见 `windows/README.md`。

## 目录结构

```
ur-lan-proxy/
├── install.sh                     # Ubuntu 交互式安装：提示输入参数 → 写入配置/服务
├── uninstall.sh                   # 停止并移除用户级 unit（默认保留配置）
├── scripts/
│   ├── select-exit.py             # 候选 provider 测速优选 → select-results.json
│   ├── pin-exit.py                # 钉住选定 provider → config.json / url.txt / selected-exit.json
│   ├── auto-exit.py               # 出口健康探测/自动切换逻辑（默认 dry-run）
│   ├── update-rulesets.sh         # CN 分流规则集下载 + 校验 + 编译 + 重启
│   └── urproxy.sh                 # Ubuntu 本机开关函数（安装时复制到配置目录并 source）
├── templates/
│   ├── config.template.json       # sing-box 配置模板（占位符由 install.sh / pin-exit.py 填充）
│   └── ur-*.service / ur-*.timer   # systemd 用户级单元
├── windows/
│   ├── install.ps1 / install.cmd  # Windows 独立服务端交互式安装（不注册开机自启）
│   ├── urproxy.ps1                # Windows 统一开关：on/off/status/set/share（local 本机 / remote 远程）
│   ├── urproxy.cmd                # 免执行策略包装
│   ├── scripts/
│   │   ├── common.ps1             # 公共函数
│   │   ├── update-rulesets.ps1    # 规则集下载/校验/编译/回滚/重启
│   │   ├── select-exit.ps1        # 候选 provider 测速优选
│   │   ├── pin-exit.ps1           # 钉住固定出口并写配置
│   │   └── auto-exit.ps1          # 出口健康探测/自动切换（默认 dry-run）
│   └── README.md
├── gateway/                       # 可选：透明网关模式（TUN + 策略路由，需 sudo，默认不装）
├── docs/
│   └── MANUAL.md                  # 运维手册
└── .gitignore
```

## 依赖

- Ubuntu（用户级 systemd，已开启 linger 或已登录）
- `sing-box` 1.14.x（`/usr/bin/sing-box`，支持 `rule-set` 与 `route.rules` 语法）
- `python3`、`curl`、`sha256sum`、`systemctl --user`
- 可选：`ufw`（需放行局域网 → 代理端口）、`gsettings`（GNOME 系统代理）
- Windows 10/11（PowerShell 5.1 与 `curl.exe` 自带）：
  - 独立服务端：用户提供的 `sing-box.exe` 1.14.x windows-amd64、URnetwork API key；无需 Python；
  - 远程客户端：仅系统自带组件即可

## 安装（Ubuntu）

```bash
cd ur-lan-proxy
./install.sh
```

脚本会逐项提示人工输入（括号内为建议默认值，直接回车接受）：

| 参数 | 说明 |
|---|---|
| Ubuntu 本机局域网 IPv4 | 自动检测并询问确认；局域网设备连它 |
| 允许访问代理的局域网网段 | 默认 `<局域网IP>/24`；sing-box 白名单 + ufw 放行都用它 |
| 代理监听端口 | 默认 `7890` |
| URnetwork 长期 API key | 不回显输入；也可先放 `~/.config/ur-lan-proxy/api-key.txt` |
| 出口优选候选位置 | 默认 `JP,KR,TW,SG` |
| 是否现在运行出口优选并钉住最佳出口 | 默认 y；运行 `select-exit.py` 后 `pin-exit.py` 钉住第一名 |
| 是否加入 `~/.bashrc` 的 `urproxy` 函数 | 默认 y |
| 是否开启 linger / 是否执行 `sudo ufw allow` | 按需 y（会调用 sudo 交互输入密码） |

安装完成后：

- 配置与运行文件在 `~/.config/ur-lan-proxy/`（600/700 权限）；密钥类文件 `api-key.txt`、`url.txt`、`config.json` 均 600。
- 用户级服务：`ur-lan-proxy.service`；定时器：`ur-ruleset-update.timer`（每日规则集）、`ur-exit-watch.timer`（每 2 分钟 dry-run 探测）。
- 本机开关：`source ~/.bashrc` 后 `urproxy on|off|status`（同时作用于当前终端环境变量与 GNOME 系统代理；`no_proxy`/`ignore-hosts` 排除本地、局域网网段与 `100.64.0.0/10`）。

> 如果跳过出口优选：之后执行
> `python3 ~/.config/ur-lan-proxy/select-exit.py --countries JP,KR,TW,SG`，
> 再 `python3 ~/.config/ur-lan-proxy/pin-exit.py`，然后 `systemctl --user enable --now ur-lan-proxy.service`。

## 安装（Windows 独立服务端）

在 Windows 上把整个项目目录复制或克隆到本机，在项目目录运行 `windows\install.cmd`（或
`powershell -NoProfile -ExecutionPolicy Bypass -File windows\install.ps1`；安装脚本需要读取项目里的 `templates\config.template.json`），按提示输入局域网 IP、CIDR、端口、
`sing-box.exe`（1.14.x）路径、URnetwork API key（可跳过）与候选位置。安装脚本会写入 `%APPDATA%\ur-lan-proxy`
（脚本、`config.template.json`、`install.conf`、`api-key.txt`、规则集），首次下载规则集，可选运行出口优选并钉住，
并在管理员权限下尝试添加仅放行 `<LAN-CIDR>` 的防火墙规则；**不注册任何开机自启/服务/计划任务**。
之后在数据目录运行 `urproxy on|off|status|set|share on|off`；详见 `windows/README.md`。

## 各设备使用

- **iPhone / iPad**：设置 → Wi‑Fi → 当前网络 ⓘ → 配置代理 → 手动 → 服务器 `<Ubuntu-IP>`、端口 `<PORT>`，认证关闭。
- **Android / 小米**：WLAN → 当前 Wi‑Fi → 代理 → 手动 → 主机名 `<Ubuntu-IP>`、端口 `<PORT>`。
- **Windows**：见 `windows/README.md`。可作为独立服务端（local，本机运行 sing-box 并可共享给局域网）或远程客户端（remote，指向另一台服务器）。把整个项目复制/克隆到 Windows；独立服务端在项目目录先运行 `windows\install.cmd`，然后：
  ```bat
  urproxy on | off | status | set | share on | share off
  ```
  远程客户端用 `urproxy set` 选 2（remote）或 `-ProxyHost <服务器IP> -ProxyPort <端口>`；旧配置（只有 `host`/`port`）自动视为 remote。
- **macOS**：系统设置 → 网络 → 当前网络 → 详细信息 → 代理 → 打开「网页代理（HTTP）」→ `<Ubuntu-IP>` / `<PORT>`。
- **CLI**：`curl -x http://<Ubuntu-IP>:<PORT> https://...`

验证（经代理的CN 外分流）：

```bash
curl -x http://<Ubuntu-IP>:<PORT> https://myip.ipip.net              # CN  → 应显示 CN IP（直连）
curl -x http://<Ubuntu-IP>:<PORT> https://api.bringyour.com/my-ip-info  # 非 CN  → 应显示所选非 CN 出口
```

## 日常运维（Ubuntu）

```bash
systemctl --user status ur-lan-proxy.service
journalctl --user -u ur-lan-proxy.service -n 50 --no-pager
ss -ltnp | grep <PORT>
~/.config/ur-lan-proxy/update-rulesets.sh      # 立即更新规则集
tail -20 ~/.config/ur-lan-proxy/auto-exit.log  # 自动探测日志（dry-run）
urproxy status                                  # 本机开关状态
```

Windows 独立版对应命令（PowerShell 5.1；数据目录 `%APPDATA%\ur-lan-proxy`）：

```bat
urproxy on | off | status | set
urproxy share on | off
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\update-rulesets.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\auto-exit.ps1"
```

## 安全说明

- 代理仅放行 `127.0.0.1` 与安装时输入的局域网网段，其余来源 reject；`ufw` 默认入站 DROP 时需按提示放行局域网网段 → 端口/tcp；Windows 需对应防火墙规则（独立版安装/`urproxy share on` 在管理员权限下自动添加 `ur-lan-proxy` 规则）。**不要把代理端口映射到公网。**
- 令牌与 API key 只存在本机 `~/.config/ur-lan-proxy/`（Linux，600）或 `%APPDATA%\ur-lan-proxy`（Windows），不要提交、上传网盘或发到聊天。
- 泄露后：在 ur.io 删除对应 proxy 并重置 API key；`url.txt`/`config.json` 重新生成即可。
- `auto-exit.py --apply` 会删除并重建 UR client（短暂中断），默认关闭，确认观察期数据后再启用。

## 卸载

```bash
./uninstall.sh            # 停用并删除用户级 unit，保留配置
./uninstall.sh --purge    # 再确认后删除 ~/.config/ur-lan-proxy
```

## 详细手册

见 `docs/MANUAL.md`（安装后用 `~/.config/ur-lan-proxy/install.conf` 里记录的实际参数理解 `Ubuntu-IP`/`PORT`/`LAN-CIDR`）。
