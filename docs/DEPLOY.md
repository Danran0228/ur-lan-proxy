# ur-lan-proxy 部署文档

本文面向**全新机器**（没有任何运行环境的 Windows 或 Ubuntu）说明部署所需依赖、准备工作和安装步骤。
脚本参数全部在安装时人工输入，仓库不含任何密钥或运行配置。

## 1. 架构与运行方式

```
局域网设备（HTTP/SOCKS 代理 <服务器IP>:<PORT>）
        │
        ▼
sing-box mixed 入站（仅放行 127.0.0.1 + <LAN-CIDR>）
        ├─ 私有 IP / 100.64.0.0/10 / geosite-cn / geoip-cn / custom-cn → direct（CN 直连）
        └─ 其余 → URnetwork 固定出口（API 钉住的 provider）→ 目标
```

## 2. 依赖清单

### 2.1 平台自带组件

| 平台 | 自带依赖 | 不需要 |
|---|---|---|
| Windows 10/11 | PowerShell 5.1、`curl.exe` | Python、Node 等运行时 |
| Ubuntu | 带用户级 systemd 的 Ubuntu、`python3`、`curl`、`sha256sum`、`systemctl --user` | — |
| Ubuntu（可选） | `ufw`（放行局域网端口）、`gsettings`（GNOME 系统代理） | — |

### 2.2 必须自行准备

| 依赖 | 说明 |
|---|---|
| sing-box | Windows：`sing-box.exe`（≥ 1.14，推荐 1.14.x windows-amd64）；Ubuntu：`/usr/bin/sing-box`（≥ 1.14，推荐 1.14.x）。低于 1.14 安装时仅提示“未经验证”，不保证配置语法兼容 |
| URnetwork 长期 API key | 形如 `urn_...`，在 ur.io 获取；用于创建/钉住出口 |
| GitHub 访问 | 首次安装与更新规则集需访问 GitHub API 下载 SagerNet `sing-geosite` / `sing-geoip` release（优先 `ghproxy.net`、`gh-proxy.com` 镜像，失败直连） |

### 2.3 运行时网络依赖

| 地址 | 用途 |
|---|---|
| `https://api.bringyour.com` | 出口优选、钉住、健康探测（`/my-ip-info` 等） |
| `https://cp.cloudflare.com/generate_204` | 代理连通性探测 |
| `https://www.gstatic.com/generate_204` | 出口延迟测速 |
| `https://speed.cloudflare.com/__down?bytes=3000000` | 出口下载测速 |
| URnetwork 分配的出口节点 | 非 CN 流量出口 |

### 2.4 权限与网络条件

- **管理员权限（可选）**：Windows 添加/禁用防火墙入站规则 `ur-lan-proxy`；非管理员安装和 `urproxy share` 会打印等价命令，不中断
- **Ubuntu**：`sudo ufw allow` 放行 `<LAN-CIDR>` → `<PORT>/tcp`（安装时可选）；用户级 systemd（可选 linger）
- **局域网参数**：本机局域网 IPv4、允许访问的 CIDR、监听端口（默认 `7890`）
- **凭据**：URnetwork API key（安装时输入或提前放到 `api-key.txt`）

### 2.5 运行时文件（均不入库）

- Windows：`%APPDATA%\ur-lan-proxy\`（脚本、`config.json`、`api-key.txt`、`url.txt`、`install.conf`、`rule-sets\`、日志）
- Ubuntu：`~/.config/ur-lan-proxy/`（目录 700，凭据文件 600）
- 本机开关配置：Windows `%APPDATA%\urproxy\config.json`；Ubuntu `~/.bashrc` 中 source 的 `urproxy` 函数

## 3. Windows 独立服务端部署

整个流程分两步：**安装**（只做一次，生成配置）和**启动**（每次需要时手动执行）。

### 3.1 第一步：准备

1. 准备 `sing-box.exe`（≥ 1.14，推荐 1.14.x windows-amd64），放在任意目录并记住路径，例如 `D:\apps\sing-box\sing-box.exe`
2. 准备 URnetwork API key（`urn_...`，在 ur.io 获取）
3. 把**整个仓库**克隆或复制到本机（不能只复制 `windows\` 目录，安装脚本需要读取 `templates\config.template.json`）
4. 用 `ipconfig` 确认本机局域网 IPv4（例如 `192.168.3.47`；多网卡或 VPN 时注意选对网卡）

### 3.2 第二步：运行安装脚本（只做一次）

在 cmd 中：

```bat
git clone ssh://git@ssh.github.com:443/Danran0228/ur-lan-proxy.git
cd ur-lan-proxy
windows\install.cmd
```

或在 PowerShell 中：

```powershell
git clone ssh://git@ssh.github.com:443/Danran0228/ur-lan-proxy.git
cd ur-lan-proxy
powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\install.ps1
```

脚本会依次提问，逐个回答：

| 提示 | 怎么答 |
|---|---|
| 本机局域网 IPv4 `[自动探测]` | 探测正确直接回车；多网卡 / VPN 时默认值可能不对，手动输入正确 IP（如 `192.168.3.47`） |
| 允许访问代理的局域网网段（CIDR） `[<IP 前三段>.0/24]` | 直接回车 |
| 代理监听端口 `[7890]` | 直接回车 |
| sing-box.exe 路径 | 输入完整路径，如 `D:\apps\sing-box\sing-box.exe`（版本低于 1.14 只提示未经验证，不中断） |
| URnetwork 长期 API key | 输入 key（不回显）；留空会跳过且不生成 `config.json` |
| 出口优选候选位置 `[JP,KR,TW,SG]` | 直接回车 |
| 现在运行出口优选并钉住最佳固定出口？ `[Y/n]` | 输入 `y`（**必须运行才会生成 `config.json`**；选 n 则稍后需手动运行 `pin-exit.ps1`） |

脚本随后自动完成：复制脚本到 `%APPDATA%\ur-lan-proxy` → 写入 `install.conf`、`api-key.txt`、`config.template.json` → 下载并编译规则集（约 1–2 分钟）→ 运行 `select-exit.ps1` + `pin-exit.ps1` 生成 `config.json` → 尝试添加防火墙规则（非管理员只打印管理员命令）。

看到 `=== 安装完成 ===` 且提示「配置 `config.json` 已生成」即安装成功。

### 3.3 第三步：启动（以后每次需要时）

cmd：

```bat
"%APPDATA%\ur-lan-proxy\urproxy.cmd" on
```

PowerShell（带引号的完整路径必须以 `&` 调用）：

```powershell
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" on
```

首次启动会先询问代理模式，选 `1 = 本机服务端（local）`；之后直接启动 sing-box 并把 Windows 系统代理指向 `127.0.0.1:7890`。

其他开关命令：

cmd：

```bat
"%APPDATA%\ur-lan-proxy\urproxy.cmd" status
"%APPDATA%\ur-lan-proxy\urproxy.cmd" off
"%APPDATA%\ur-lan-proxy\urproxy.cmd" set
"%APPDATA%\ur-lan-proxy\urproxy.cmd" share on
"%APPDATA%\ur-lan-proxy\urproxy.cmd" share off
```

PowerShell：

```powershell
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" status
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" off
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" set
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share on
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share off
```

- 把 `%APPDATA%\ur-lan-proxy` 加入用户 `PATH` 后可直接敲 `urproxy`
- 不注册开机自启 / Windows 服务 / 计划任务，需要时手动 `urproxy on`

### 3.4 第四步：局域网共享（可选）

默认 `listen=0.0.0.0`，但还需管理员放行防火墙（非管理员安装时会打印等价命令）：

```powershell
Remove-NetFirewallRule -DisplayName 'ur-lan-proxy' -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName 'ur-lan-proxy' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 7890 -RemoteAddress '<LAN-CIDR>'
```

局域网设备的 HTTP/SOCKS 代理填 `<本机局域网IP>:<PORT>`（如 `192.168.3.47:7890`）。

### 3.5 验证

```powershell
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" status
curl.exe -s -o NUL -w "%{http_code}\n" -x http://127.0.0.1:7890 https://cp.cloudflare.com/generate_204
curl.exe -s -x http://127.0.0.1:7890 https://myip.ipip.net
curl.exe -s -x http://127.0.0.1:7890 https://api.bringyour.com/my-ip-info
```

预期：`status` 显示 sing-box 运行中且端口可达；`204`；CN IP 为直连出口；非 CN 为所选 URnetwork 出口。

## 4. Ubuntu 部署

### 4.1 准备

1. Ubuntu（带用户级 systemd），安装 `python3`、`curl`、`coreutils`（`sha256sum`）
2. 准备 `/usr/bin/sing-box`（≥ 1.14，推荐 1.14.x）
3. 准备 URnetwork API key

### 4.2 安装

```bash
git clone git@github.com:Danran0228/ur-lan-proxy.git
cd ur-lan-proxy
./install.sh
```

按提示输入参数（局域网 IP、CIDR、端口、API key、候选位置、是否立即优选并钉住等）。安装后：

```bash
source ~/.bashrc
urproxy on
urproxy status
systemctl --user status ur-lan-proxy.service
```

- 用户级服务/定时器：`ur-lan-proxy.service`、`ur-ruleset-update.timer`（每日规则集）、`ur-exit-watch.timer`（每 2 分钟 dry-run 探测）
- 可选：`sudo ufw allow from <LAN-CIDR> to any port <PORT> proto tcp`

### 4.3 验证

```bash
curl -x http://<Ubuntu-IP>:<PORT> https://myip.ipip.net
curl -x http://<Ubuntu-IP>:<PORT> https://api.bringyour.com/my-ip-info
curl -x http://127.0.0.1:<PORT> -s -o /dev/null -w '%{http_code}\n' https://cp.cloudflare.com/generate_204
```

## 5. 其他设备接入

| 设备 | 设置位置 |
|---|---|
| iPhone / iPad | 设置 → Wi‑Fi → 当前网络 ⓘ → 配置代理 → 手动 → `<服务器IP>` / `<PORT>`，认证关闭 |
| Android | WLAN → 当前 Wi‑Fi → 代理 → 手动 → `<服务器IP>` / `<PORT>` |
| macOS | 系统设置 → 网络 → 详细信息 → 代理 → 网页代理（HTTP）→ `<服务器IP>` / `<PORT>` |
| Windows | 设置 → 网络和 Internet → 代理 → 手动设置代理，或远程客户端模式 `urproxy set -ProxyHost <服务器IP> -ProxyPort <PORT>` |

## 6. 日常运维与升级

- 更新规则集：
  - Windows：`powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\update-rulesets.ps1"`
  - Ubuntu：`~/.config/ur-lan-proxy/update-rulesets.sh`
- 出口健康探测默认 dry-run，日志 `auto-exit.log`；真正切换需 `--apply` / `-Apply`
- 自定义规则集：`rule-sets/custom-cn.json`（默认空集合，首次安装/更新自动创建；config 以 source 模式直接引用，改完无需编译；可用命令行工具 `custom-cn.py`（Linux）/ `custom-cn.ps1`（Windows）增删改查，写操作自动校验并重启、失败回滚；规则集更新脚本会校验源文件，非法时保留旧官方规则集并报错；详见 [`MANUAL.md`](MANUAL.md)）
- 卸载：
  - Windows：`urproxy off` 后删除 `%APPDATA%\ur-lan-proxy` 与 `%APPDATA%\urproxy`，删除防火墙规则 `ur-lan-proxy`
  - Ubuntu：`./uninstall.sh`（加 `--purge` 删除配置目录）

## 7. 注意事项

- 代理端口无认证，**不要映射到公网**；只放行 `<LAN-CIDR>`
- URnetwork 免费档：每天 30 GiB（UTC 00:00 重置）、同时 1 个 active proxy
- `api-key.txt`、`url.txt`、`config.json` 视同密码，不要提交或外发
- 更多运维细节见 [`MANUAL.md`](MANUAL.md) 与 [`../windows/README.md`](../windows/README.md)
