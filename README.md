# ur-lan-proxy

在 **Ubuntu** 或 **Windows** 上运行一个 HTTP/SOCKS 局域网代理（[sing-box](https://github.com/SagerNet/sing-box)），
上游是 **URnetwork** 固定出口。局域网里的手机、平板、电脑只要把 HTTP/SOCKS 代理指向这台机器即可：
**CN 域名/IP 直连，其余走非 CN 出口**。

- 所有参数（局域网 IP、允许网段、端口、URnetwork API key、候选位置等）都在**安装时人工输入**，不写死在代码里；
- 仓库**不含任何令牌、API key 或运行配置**（运行时文件均在 `.gitignore` 中）；
- Ubuntu 与 Windows 独立版各带一个 `urproxy on|off|status|set` 开关；Windows 还可作为远程客户端指向另一台服务器；
- 全部功能均为脚本：安装、开关、规则集更新、出口优选/钉住、健康探测（默认 dry-run，只记日志不切换）。

## 目录

- [特性](#特性)
- [工作原理](#工作原理)
- [环境要求](#环境要求)
- [Ubuntu 安装](#ubuntu-安装)
- [Windows 独立服务端安装](#windows-独立服务端安装)
- [Windows 远程客户端](#windows-远程客户端)
- [其他设备接入](#其他设备接入)
- [验证](#验证)
- [日常运维](#日常运维)
- [自动出口探测与切换](#自动出口探测与切换)
- [安全说明](#安全说明)
- [故障排查](#故障排查)
- [项目结构](#项目结构)
- [文档](#文档)
- [已知限制](#已知限制)
- [许可](#许可)

## 特性

- **一个端口同时支持 HTTP / SOCKS**：sing-box `mixed` 入站，局域网设备手动填 `<服务器IP>:<PORT>` 即可（无认证）。
- **CN 直连分流**：私有 IP、`100.64.0.0/10`、`geosite-cn`、`geoip-cn`、`custom-cn` 走直连，不消耗 URnetwork 流量；其余走非 CN 出口。
- **自定义规则集 custom-cn**：用户自维护（默认空集合），用于补 `geosite-cn` / `geoip-cn` 漏网的域名/IP；`config.json` 以 source 模式直接引用可编辑的 `rule-sets/custom-cn.json`，改完无需编译，校验并重启即生效；提供命令行维护工具 `custom-cn.py` / `custom-cn.ps1`（`list` / `find` / `test` / `add` / `edit` / `delete`），写操作自动校验并在失败时回滚。
- **固定出口**：通过 URnetwork API 钉住一个 provider，不随默认出口轮换；`select-exit` 可对候选测速优选（按 IPv4 能力筛选、优先官方 tier 较低者，并打印账号当日流量余额），`pin-exit` 写入配置。
- **规则集每日更新**（Ubuntu 定时器；Windows 手动运行）：下载 SagerNet 规则库，校验 sha256、编译 `.srs`，失败自动回滚。
- **出口健康探测**：`auto-exit` 按阈值判断是否切换，**默认 dry-run**；`--apply`/`-Apply` 需手动开启。
- **本机开关 `urproxy`**：Ubuntu（终端环境变量 + GNOME 系统代理）；Windows（系统代理 + 用户环境变量），支持本机服务端与远程客户端两种模式。
- **Windows 独立服务端**：PowerShell 5.1 实现，不依赖 Python，不注册开机自启/服务/计划任务；可用 `urproxy share on|off` 开关局域网共享。
- **零仓库密钥**：安装时交互输入参数并写入用户目录（Linux 600 权限；Windows `%APPDATA%`）。

## 工作原理

```
局域网设备（iPhone / iPad / Android / Windows / macOS / Linux …）
   │  手动设置 HTTP/SOCKS 代理 <服务器IP>:<PORT>
   ▼
Ubuntu / Windows 独立版  <PORT>（sing-box mixed 入站；来源白名单 127.0.0.1 + <LAN-CIDR>，其余 reject）
   ├─ 私有 IP / 100.64.0.0/10 / geosite-cn / geoip-cn / custom-cn → direct（宽带直连，不耗 UR 流量）
   └─ 其他 → HTTP outbound + TLS → URnetwork 固定出口（API 钉住的 provider）→ 目标
```

- URnetwork 免费档参考：**30 GiB/天**（UTC 00:00 重置，UTC+8 08:00）、同时 **1 个 active proxy**。
- 规则集 `geosite-cn.srs` / `geoip-cn.srs` 由 SagerNet `sing-geosite` / `sing-geoip` 发布转换（sha256 校验）；`custom-cn` 直接以 source 模式引用用户可编辑的 `rule-sets/custom-cn.json`，默认空集合，无需编译；规则集更新脚本会校验该源文件，失败时保留旧官方规则集并报错。
- 需要额外直连的域名/IP：可写入 `custom-cn` 规则集（见 `docs/MANUAL.md`），或在 `config.json` 的 `route.rules` 里、`geosite-cn` 规则之前加一条
  `{"domain_suffix": ["example.com"], "action": "route", "outbound": "direct"}`（改完 `sing-box check` 后重启）。
- 默认只代理 HTTP/SOCKS（设备侧需支持手动设置代理）；透明网关模式见 `gateway/`（可选，需 sudo，默认不装）。

## 环境要求

| 平台 | 要求 |
|---|---|
| Ubuntu（服务端） | 带用户级 systemd 的 Ubuntu；`sing-box` **≥ 1.14**（推荐 1.14.x；安装时校验，低于 1.14 拒绝、非 1.14.x 提示未验证；`/usr/bin/sing-box`，支持 `rule-set` / `route.rules` 语法）；`python3`、`curl`、`sha256sum`、`systemctl --user`；可选 `ufw`（放行局域网 → 端口）、`gsettings`（GNOME 系统代理） |
| Windows 独立服务端 | Windows 10/11 自带 PowerShell 5.1 与 `curl.exe`；`sing-box.exe` **≥ 1.14（推荐 1.14.x）windows-amd64**（自行下载，安装时指定路径；低于 1.14 拒绝、非 1.14.x 提示未验证）；**无需 Python** |
| Windows 远程客户端 | 仅系统自带组件 |
| 通用 | URnetwork 账号与长期 API key（形如 `urn_...`，在 ur.io 获取） |

## Ubuntu 安装

```bash
git clone git@github.com:Danran0228/ur-lan-proxy.git
cd ur-lan-proxy
./install.sh
```

脚本会逐项提示人工输入（回车接受默认值）：

| 参数 | 说明 |
|---|---|
| Ubuntu 本机局域网 IPv4 | 自动探测并询问确认；局域网设备连它 |
| 允许访问代理的局域网网段 | 默认 `<局域网IP>/24`；sing-box 来源白名单 + ufw 放行都用它 |
| 代理监听端口 | 默认 `7890` |
| URnetwork 长期 API key | 不回显输入；也可先放 `~/.config/ur-lan-proxy/api-key.txt` |
| 出口优选候选位置 | 默认 `JP,KR,TW,SG` |
| 是否现在运行出口优选并钉住最佳出口 | 默认 y；运行 `select-exit.py` 后 `pin-exit.py` 钉住第一名 |
| 是否加入 `~/.bashrc` 的 `urproxy` 函数 | 默认 y |
| 是否开启 linger / 是否执行 `sudo ufw allow` | 按需 y（会调用 sudo 交互输入密码） |

安装完成后：

- 配置与运行文件在 `~/.config/ur-lan-proxy/`（目录 700；`api-key.txt`、`url.txt`、`config.json` 等 600）；
- 用户级服务与定时器：`ur-lan-proxy.service`、`ur-ruleset-update.timer`（每日规则集）、`ur-exit-watch.timer`（每 2 分钟 dry-run 探测）；
- 本机开关：`source ~/.bashrc` 后 `urproxy on|off|status`（终端环境变量 + GNOME 系统代理；`no_proxy`/`ignore-hosts` 排除本地、局域网网段与 `100.64.0.0/10`）。

如果安装时跳过了出口优选：

```bash
python3 ~/.config/ur-lan-proxy/select-exit.py --countries JP,KR,TW,SG
python3 ~/.config/ur-lan-proxy/pin-exit.py
systemctl --user enable --now ur-lan-proxy.service
```

## Windows 独立服务端安装

把**整个项目**复制或克隆到 Windows（安装脚本需要读取 `templates\config.template.json`），在项目目录运行：

```bat
windows\install.cmd
```

按提示输入局域网 IP、CIDR、端口、`sing-box.exe`（≥ 1.14，推荐 1.14.x）路径、URnetwork API key（可跳过）与候选位置。

- 数据目录：`%APPDATA%\ur-lan-proxy`（脚本、`config.template.json`、`install.conf`、`api-key.txt`、规则集、日志）；
- 首次安装会下载并编译规则集，可选运行 `select-exit.ps1` + `pin-exit.ps1`；
- 防火墙：管理员权限下自动添加仅放行 `<LAN-CIDR>` 的入站规则 `ur-lan-proxy`；非管理员会打印等价的管理员命令；
- **不注册任何开机自启 / Windows 服务 / 计划任务**，需要时手动 `urproxy on`。

之后（把 `%APPDATA%\ur-lan-proxy` 加入用户 `PATH` 后可直接敲 `urproxy`；否则用完整路径）。

cmd：

```bat
urproxy on            :: 启动本机 sing-box 并把 Windows 系统代理指到 127.0.0.1:<PORT>
urproxy off           :: 关闭系统代理并停止本机 sing-box
urproxy status        :: 查看模式、进程、端口、系统代理状态
urproxy set           :: 1 = 本机服务端 local（默认）；2 = 远程客户端 remote
urproxy share on|off  :: 仅 local：开启/关闭局域网共享（listen 0.0.0.0 / 127.0.0.1 + 防火墙）
```

PowerShell（完整路径必须以 `&` 调用；不要照搬 cmd 的 `"path" 参数` 写法）：

```powershell
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" on            # 启动本机 sing-box 并把 Windows 系统代理指到 127.0.0.1:<PORT>
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" off           # 关闭系统代理并停止本机 sing-box
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" status        # 查看模式、进程、端口、系统代理状态
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" set           # 1 = 本机服务端 local（默认）；2 = 远程客户端 remote
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share on      # 仅 local：开启局域网共享（listen 0.0.0.0 + 防火墙）
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share off     # 仅 local：关闭局域网共享（listen 127.0.0.1 + 防火墙）
```

规则集更新、出口优选、探测（无计划任务，按需手动运行）：

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\update-rulesets.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\select-exit.ps1" -Countries JP,KR,TW,SG -Pace 13
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\pin-exit.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\auto-exit.ps1"
```

完整说明与故障排查见 [`windows/README.md`](windows/README.md)。

## Windows 远程客户端

不运行本地服务端，仅把 Windows 系统代理指向另一台运行 ur-lan-proxy 的服务器（Ubuntu 或 Windows 独立版均可）。

cmd：

```bat
urproxy set                           :: 选 2 = 远程客户端，按提示输入服务器 IP 与端口
urproxy set -ProxyHost 192.168.1.10 -ProxyPort 7890
urproxy on | off | status
```

PowerShell：

```powershell
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" set           # 选 2 = 远程客户端，按提示输入服务器 IP 与端口
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" set -ProxyHost 192.168.1.10 -ProxyPort 7890
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" on            # off / status 同理
```

旧版仅含 `{host, port}` 的 `%APPDATA%\urproxy\config.json` 会自动按 remote 模式读取。

## 其他设备接入

| 设备 | 设置位置 |
|---|---|
| iPhone / iPad | 设置 → Wi‑Fi → 当前网络 ⓘ → 配置代理 → 手动 → 服务器 `<服务器IP>`、端口 `<PORT>`，认证关闭 |
| Android / 小米 | WLAN → 当前 Wi‑Fi → 代理 → 手动 → 主机名 `<服务器IP>`、端口 `<PORT>` |
| macOS | 系统设置 → 网络 → 当前网络 → 详细信息 → 代理 → 打开「网页代理（HTTP）」→ `<服务器IP>` / `<PORT>` |
| Windows | 见 [`windows/README.md`](windows/README.md)；或设置 → 网络和 Internet → 代理 → 手动设置代理 |
| CLI / 单条命令 | `curl -x http://<服务器IP>:<PORT> https://...` |

> 只对支持手动 HTTP/SOCKS 代理的设备/应用有效；不读取系统代理的应用需在应用内单独配置。不要把代理端口暴露到公网。

## 验证

```bash
# 经代理访问：CN 应显示 CN IP（直连）；非 CN 应显示所选 URnetwork 出口
curl -x http://<服务器IP>:<PORT> https://myip.ipip.net
curl -x http://<服务器IP>:<PORT> https://api.bringyour.com/my-ip-info

# 本机探测（应返回 204）
curl -x http://127.0.0.1:<PORT> -s -o /dev/null -w '%{http_code}\n' https://cp.cloudflare.com/generate_204
```

Windows 可用 `urproxy status` 查看状态，`curl.exe -s -o NUL -w "%{http_code}\n" -x http://127.0.0.1:<PORT> https://cp.cloudflare.com/generate_204` 返回 `204`。

## 日常运维

Ubuntu：

```bash
systemctl --user status ur-lan-proxy.service
journalctl --user -u ur-lan-proxy.service -n 50 --no-pager
ss -ltnp | grep <PORT>
~/.config/ur-lan-proxy/update-rulesets.sh       # 立即更新规则集
tail -20 ~/.config/ur-lan-proxy/auto-exit.log   # 自动探测日志（dry-run）
urproxy status                                   # 本机开关状态
```

Windows 独立版：见上文「Windows 独立服务端安装」的命令；数据目录 `%APPDATA%\ur-lan-proxy`（`sing-box.log`、`update-rulesets.log`、`auto-exit.log`）。

更换/重新优选出口、修改端口或局域网网段等详细步骤见 [`docs/MANUAL.md`](docs/MANUAL.md)。

## 自动出口探测与切换

- 健康探测每轮经本地 sing-box 发 2 次请求 + 1 次直连代理 URL；触发条件、冷却与候选顺序见 `scripts/auto-exit.py` 顶部注释（Windows 版 `windows/scripts/auto-exit.ps1` 同逻辑同阈值）。
- **默认 dry-run**：只写日志（出现 `WOULD-SWITCH` 表示本可切换）与状态文件，不改配置。
- 开启自动切换需手动：Linux 在 `ur-exit-watch.service` 的 `ExecStart` 末尾加 `--apply`；Windows 手动运行时加 `-Apply`。`--apply` 会删除并重建 UR client（短暂中断），建议先观察日志确认误报率。

## 安全说明

- 代理仅放行 `127.0.0.1` 与安装时输入的局域网网段，其余来源 reject；Linux 需 `ufw` 放行局域网 → 端口/tcp，Windows 需对应防火墙规则。**不要把代理端口映射到公网**（代理本身无认证）。
- 令牌与 API key 只保存在本机：Linux `~/.config/ur-lan-proxy/`（600）；Windows `%APPDATA%\ur-lan-proxy`。不要提交、上传网盘或发到聊天。
- 泄露后：在 ur.io 删除对应 proxy 并重置 API key；重新运行 `pin-exit` 生成新的 `url.txt` / `config.json`。
- 脚本不会把令牌/API key 打印到日志（`auto-exit` 对代理主机名做了脱敏）。

## 故障排查

| 现象 | 检查/处理 |
|---|---|
| 设备连不上 / 超时 | 同一局域网？服务在跑？端口在听？防火墙是否放行？见 [`docs/MANUAL.md`](docs/MANUAL.md) 第 6 节 / [`windows/README.md`](windows/README.md) |
| CN 网站不通 | 规则集是否存在；运行 `update-rulesets` 并查看日志 |
| 非 CN 不通或很慢 | 看 `auto-exit.log` 与服务日志；若出口 503/EOF，重跑 `select-exit` + `pin-exit` |
| 100 网段（Tailscale 等）不通 | 确认 `config.json` 有 `100.64.0.0/10 → direct` 规则；`urproxy` 的 `no_proxy` 已排除 |
| 本机没走代理 | Ubuntu 执行 `urproxy on`（新终端生效）；Windows 执行 `urproxy on` |
| Windows 局域网设备连不上 | 管理员身份运行安装或 `urproxy share on` 以添加防火墙规则；确认 `urproxy status` 显示 `listen=0.0.0.0` |

## 项目结构

```
ur-lan-proxy/
├── install.sh                     # Ubuntu 交互式安装：提示输入参数 → 写入配置/服务
├── uninstall.sh                   # 停止并移除用户级 unit（默认保留配置）
├── scripts/
│   ├── select-exit.py             # 候选 provider 测速优选 → select-results.json
│   ├── pin-exit.py                # 钉住选定 provider → config.json / url.txt / selected-exit.json
│   ├── custom-cn.py               # custom-cn 规则集命令行维护（增删改查/测试，自动校验+重启）
│   ├── auto-exit.py               # 出口健康探测/自动切换逻辑（默认 dry-run）
│   ├── update-rulesets.sh         # CN 分流规则集下载 + 校验 + 编译 + 重启
│   └── urproxy.sh                 # Ubuntu 本机开关函数（安装时复制到配置目录并 source）
├── templates/
│   ├── config.template.json       # sing-box 配置模板（占位符由 install.sh / pin-exit.py 填充）
│   ├── custom-cn.template.json    # 自定义规则集默认空模板
│   └── ur-*.service / ur-*.timer  # systemd 用户级单元
├── windows/
│   ├── install.ps1 / install.cmd  # Windows 独立服务端交互式安装（不注册开机自启）
│   ├── urproxy.ps1 / urproxy.cmd  # Windows 统一开关：on/off/status/set/share（local / remote）
│   ├── scripts/
│   │   ├── common.ps1             # 公共函数
│   │   ├── update-rulesets.ps1    # 规则集下载/校验/编译/回滚/重启
│   │   ├── select-exit.ps1        # 候选 provider 测速优选
│   │   ├── pin-exit.ps1           # 钉住固定出口并写配置
│   │   ├── custom-cn.ps1          # custom-cn 规则集命令行维护（Windows，自动校验+重启）
│   │   └── auto-exit.ps1          # 出口健康探测/自动切换（默认 dry-run）
│   └── README.md
├── gateway/                       # 可选：透明网关模式（TUN + 策略路由，需 sudo，默认不装）
├── docs/
│   ├── DEPLOY.md                  # 部署文档（全新机器依赖与安装步骤）
│   └── MANUAL.md                  # 运维手册
└── .gitignore
```

## 文档

- [`docs/DEPLOY.md`](docs/DEPLOY.md) — 部署文档（依赖清单、Windows / Ubuntu 全新机器部署与验证）
- [`docs/MANUAL.md`](docs/MANUAL.md) — Ubuntu 运维手册（组成、常用命令、更换出口、故障排查、卸载）
- [`windows/README.md`](windows/README.md) — Windows 独立服务端与远程客户端完整说明

## 已知限制

- URnetwork 免费档：每天 30 GiB（UTC 00:00 重置）、同时 1 个 active proxy；共享出口的握手延迟常有数秒级抖动。
- 规则集更新依赖 GitHub API/发布资源（带镜像回退）；失败时保留旧规则集。
- 除可选的 `gateway/` 透明网关模式外，设备需要手动设置 HTTP/SOCKS 代理；不读取系统代理的应用需单独配置。
- 自动切换默认关闭（dry-run）；Windows 独立版按设计不注册开机自启（`urproxy on` 手动启动）。
- Windows 版全部为 PowerShell 5.1 脚本，首次部署请按「验证」一节在本机确认。

## 许可

[MIT](LICENSE)
