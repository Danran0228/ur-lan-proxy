# URnetwork 代理 · Windows 版（urproxy）

适用：Windows 10/11。支持两种用法：

- **A. Windows 独立服务端（local）**：Windows 本机直接运行 sing-box，提供本机代理，并可通过开关决定是否共享给局域网设备，不依赖 Linux。
- **B. 远程客户端（remote）**：把 Windows 系统代理指向另一台运行 ur-lan-proxy 的服务器（原有功能，继续可用）。

所有脚本均为 PowerShell 5.1（Windows 10/11 自带），不需要 Python。安装脚本**不会**注册 Windows 服务、计划任务、启动项等任何开机自启。

## 文件

| 文件 | 说明 |
|---|---|
| `install.ps1` / `install.cmd` | 交互式安装 Windows 独立服务端 |
| `urproxy.ps1` / `urproxy.cmd` | 统一开关：`on` / `off` / `status` / `set` / `share on|off` |
| `scripts/common.ps1` | 公共函数（安装时复制到数据目录，供其它脚本使用） |
| `scripts/update-rulesets.ps1` | 下载、校验、编译官方 CN 分流规则集并替换/重启，同时校验 custom-cn 源文件 |
| `scripts/select-exit.ps1` | 候选 provider 测速优选 → `select-results.json` |
| `scripts/pin-exit.ps1` | 钉住选定 provider → `config.json` / `url.txt` / `selected-exit.json` |
| `scripts/custom-cn.ps1` | custom-cn 规则集命令行维护（增删改查/测试，自动校验+重启） |
| `scripts/auto-exit.ps1` | 出口健康探测/自动切换逻辑（默认 dry-run） |
| `README.md` | 本说明 |

安装后数据目录为 `%APPDATA%\ur-lan-proxy`，脚本、模板、规则集、日志与状态都在这里；本机开关的配置在 `%APPDATA%\urproxy\config.json`。

---

# A. Windows 独立服务端

## 依赖

- Windows 10/11 自带 **PowerShell 5.1**
- Windows 自带 **`curl.exe`**（网络探测与下载使用；脚本中统一写 `curl.exe`）
- **`sing-box.exe` ≥ 1.14（推荐 1.14.x）windows-amd64**（需自行下载；安装时指定路径或从 PATH 查找，安装时会校验可执行且版本 ≥ 1.14；低于 1.14 拒绝，非 1.14.x 仅提示“未经验证”后允许继续）
- **URnetwork 长期 API key**（安装时人工输入，不回显；也可留空跳过，稍后放在 `api-key.txt`）
- 无需 Python，无需管理员权限（防火墙规则可由管理员另行添加）

## 安装

1. 把**整个项目目录**复制或克隆到 Windows（`install.ps1` 需要读取项目里的 `templates\config.template.json`，只复制 `windows\` 会找不到模板）；在项目目录下运行 `windows\install.cmd`。
2. 运行 `install.cmd`，或执行：
   ```bat
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
   ```
3. 按提示逐项输入（括号内为默认值，直接回车接受）：
   - 本机局域网 IPv4（自动探测默认值，请确认）
   - 允许访问代理的局域网网段 CIDR（默认 `<IPv4 前三段>.0/24`，会校验格式）
   - 代理监听端口（默认 `7890`）
   - `sing-box.exe` 路径（也可直接输入 `sing-box` 从 PATH 查找；要求 ≥ 1.14，推荐 1.14.x）
   - URnetwork API key（`Read-Host -AsSecureString`，不回显；已有 `api-key.txt` 会询问是否复用；允许留空跳过）
   - 出口优选候选位置（默认 `JP,KR,TW,SG`）
4. 安装脚本会：
   - 创建 `%APPDATA%\ur-lan-proxy` 及 `rule-sets\`；
   - 复制 `urproxy.ps1`、`urproxy.cmd`、`scripts\*.ps1` 到数据目录；
   - 读取项目 `templates\config.template.json`，渲染为 `%APPDATA%\ur-lan-proxy\config.template.json`（替换端口、网段、数据目录路径；保留 `__SERVER__` / `__SERVER_PORT__` 供 `pin-exit.ps1` 填写），并校验 JSON 合法；
   - 写入 `install.conf`（`KEY="value"`，含 `LAN_IP` / `LAN_CIDR` / `PORT` / `SING_BOX` / `SELECT_COUNTRIES`）与 `api-key.txt`；
   - 所有数据文件均为 **UTF-8 无 BOM**；
   - 首次没有规则集时运行 `update-rulesets.ps1`；
   - 如有 API key，询问是否现在运行 `select-exit.ps1` 并 `pin-exit.ps1`；
   - 防火墙：管理员会用 `New-NetFirewallRule` 放行入站 TCP `<PORT>` 且 `-RemoteAddress <LAN_CIDR>`（规则名 `ur-lan-proxy`）；非管理员只打印等价的管理员 PowerShell 命令，不会中断安装。
5. 安装完成会打印用法摘要。**不注册任何开机自启/服务/计划任务**；需要时手动 `urproxy on`，不用时 `urproxy off`。

数据目录里的主要文件：

| 文件 | 说明 |
|---|---|
| `config.template.json` | 已填端口/网段/路径的模板（`__SERVER__` / `__SERVER_PORT__` 待 pin 填） |
| `config.json` | 实际 sing-box 配置（`pin-exit.ps1` 生成） |
| `install.conf` | 安装参数 |
| `api-key.txt` / `url.txt` | 凭据，视同密码，不要外发 |
| `selected-exit.json` / `select-results.json` | 当前钉住的出口与优选结果 |
| `rule-sets\geosite-cn.srs` / `geoip-cn.srs` / `custom-cn.json` | CN 分流规则集与自定义规则集（`custom-cn.json` 为 source 模式的可编辑源文件，无需编译） |
| `sing-box.log` / `sing-box.pid` | 本机 sing-box 日志与进程号（由 `urproxy on` 维护） |
| `update-rulesets.log` / `auto-exit.log` / `auto-exit-state.json` | 规则集与探测日志/状态 |

## urproxy 命令

`%APPDATA%\ur-lan-proxy` 加入用户 `PATH` 后可直接敲 `urproxy`；否则用完整路径。

cmd：

```bat
"%APPDATA%\ur-lan-proxy\urproxy.cmd" set
"%APPDATA%\ur-lan-proxy\urproxy.cmd" on
"%APPDATA%\ur-lan-proxy\urproxy.cmd" status
"%APPDATA%\ur-lan-proxy\urproxy.cmd" off
"%APPDATA%\ur-lan-proxy\urproxy.cmd" share on
"%APPDATA%\ur-lan-proxy\urproxy.cmd" share off
```

PowerShell（带引号的完整路径必须以 `&` 调用，否则会报 `表达式或语句中包含意外的标记`）：

```powershell
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" set
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" on
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" status
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" off
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share on
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share off
```

| 命令 | 作用 |
|---|---|
| `urproxy set` | 交互选择模式：`1` = 本机服务端（local），`2` = 远程客户端（remote）。local 从 `install.conf` 读 `PORT`（未安装会提示先运行 `install.ps1`）；remote 提示输入服务器 IP 和端口。保存到 `%APPDATA%\urproxy\config.json`。 |
| `urproxy on` | local：启动本机 sing-box（`Start-Process` 隐藏窗口，`run -c %APPDATA%\ur-lan-proxy\config.json`，stderr 日志重定向到 `sing-box.log`，PID 写 `sing-box.pid`；已在跑不重复启动；等待端口可达），再将 Windows 系统代理（Internet Settings 注册表 + WinINet 刷新 + 用户环境变量 `HTTP_PROXY` / `HTTPS_PROXY` / `NO_PROXY` + 环境变量广播）指向 `127.0.0.1:<port>`。remote：把系统代理指向保存的 `host:port`（不可达时警告）。 |
| `urproxy off` | 关闭系统代理并清理用户环境变量；若为 local 模式且本机 sing-box 在跑（按 `sing-box.pid`），停止进程并清理 PID 文件。 |
| `urproxy status` | 显示系统代理状态、当前会话环境变量、模式。local 显示 sing-box 进程、端口可达性和共享状态；remote 显示保存服务器可达性。 |
| `urproxy share on` | 仅 local：把 `config.json` 的 inbound `listen` 设为 `0.0.0.0`，确保防火墙规则放行（非管理员提示管理员命令）；若 sing-box 在运行则重启生效。 |
| `urproxy share off` | 仅 local：把 `config.json` 的 inbound `listen` 设为 `127.0.0.1`，禁用 `ur-lan-proxy` 防火墙规则（非管理员提示管理员命令）；若在运行则重启生效。 |

- **默认安装后为共享开启**（模板 `listen` 为 `0.0.0.0`，安装时已尝试添加防火墙规则）；不需要局域网共享时执行 `urproxy share off`。
- 非交互参数：`urproxy set -ProxyHost <IP> -ProxyPort <端口>` 或 `urproxy on -ProxyHost <IP> -ProxyPort <端口>`（给了 host 视为 remote）。
- 配置文件 `%APPDATA%\urproxy\config.json`：`{"mode":"local","host":"127.0.0.1","port":7890}` 或 `{"mode":"remote","host":"<服务器IP>","port":7890}`。**旧配置只有 `host` / `port` 没有 `mode` 时视为 remote**，保持原客户端行为。
- 系统代理与环境变量说明同 B 节：遵循系统代理的浏览器/应用与新建终端生效，已开的 cmd 需重开；当前 PowerShell 立即生效。

## 更新规则集

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\update-rulesets.ps1"
```

- 通过 GitHub API 取 SagerNet `sing-geosite` / `sing-geoip` latest tag；下载 `geosite-cn.db`、`geoip-cn.db` 及各自 `.sha256sum`（优先 `ghproxy.net`、`gh-proxy.com` 镜像，最后直连）。
- `Get-FileHash` 校验 sha256；用 `sing-box geosite/geoip ... export` 导出 JSON，再 `sing-box rule-set compile` 编译；替换 `rule-sets\geosite-cn.srs` / `geoip-cn.srs`，失败自动回滚旧文件。
- 同时确保 `rule-sets\custom-cn.json` 存在（源文件不存在时创建默认空集合，不覆盖已有文件）；替换官方规则集前先用 `sing-box rule-set compile` 校验源文件合法性（仅校验，不产出/替换 `.srs`）。校验失败时记录 `FAIL custom-cn source invalid (kept old)` 并以非零退出，已安装的官方规则集保持不变。
- 有 `config.json` 时运行 `sing-box check`，失败仅回滚官方 `geosite-cn.srs` / `geoip-cn.srs`（自定义源文件保留）；若本机 sing-box 正在运行（同一 `sing-box.pid` 协议）则重启生效。
- 结果写入 `update-rulesets.log`。**不安装定时任务**，需要更新时手动运行（或自行决定是否另行调度）。

### 自定义分流规则集 custom-cn

在 `geosite-cn` / `geoip-cn` 之外，可编辑 `%APPDATA%\ur-lan-proxy\rule-sets\custom-cn.json` 补充漏网域名/IP（默认空集合）；配置以 source 模式直接引用 `custom-cn.json`（无需编译），`custom-cn` 规则集同样走 `direct`。

格式示例（`domain` / `domain_suffix` / `ip_cidr` 分别放在不同的 rule 对象里，不要混用）：

```json
{
  "version": 1,
  "rules": [
    { "domain": ["example.org"] },
    { "domain_suffix": ["example.com"] },
    { "ip_cidr": ["203.0.113.0/24"] }
  ]
}
```

命令行维护（安装后位于 `%APPDATA%\ur-lan-proxy\custom-cn.ps1`）：

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" list
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" list -Type domain
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" find example
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" test example.com
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" add domain_suffix example.com
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" add ip_cidr 203.0.113.0/24
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" edit domain_suffix example.com example.net
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\custom-cn.ps1" delete domain_suffix example.net
```

- 类型 `type` 为 `domain` / `domain_suffix` / `domain_keyword` / `ip_cidr`；`edit` 别名 `modify`，`delete` 别名 `rm` / `remove`；`test` 用 `sing-box.exe rule-set match -f source` 只读检查，命中返回 0、未命中返回 1；`list` / `find` / `test` 只读；`-Help` / `--help` 查看帮助。
- 写操作（`add` / `edit` / `delete`）自动执行 `sing-box check -c "%APPDATA%\ur-lan-proxy\config.json"`：失败时打印 sing-box 错误摘要、恢复原 `custom-cn.json` 并退出非 0（不重启）；成功后调用 `Restart-UrLocalSingBox` 重启本机 sing-box。若因权限（如管理员进程 Access denied）无法停止旧进程，JSON 保持新内容，返回非 0 并提示：请在管理员 PowerShell 执行 `urproxy off` 再 `urproxy on`。重复 `add` 与相同值的 `edit` 为幂等提示（退出码 0，不写文件、不重启）。

修改后校验并重启（source 模式无需编译；`sing-box.exe` 可用安装时的路径或加入 PATH）：

```bat
sing-box.exe check -c "%APPDATA%\ur-lan-proxy\config.json"
"%APPDATA%\ur-lan-proxy\urproxy.cmd" off
"%APPDATA%\ur-lan-proxy\urproxy.cmd" on
```

`update-rulesets.ps1` 仍负责更新官方规则集：不覆盖自定义源文件，源文件不存在时创建默认空集合；替换官方规则集前先校验 `custom-cn.json`，非法时记录 `FAIL custom-cn source invalid (kept old)` 并退出，已安装的官方规则集保持不变。

已有安装升级：将 `config.json` / `config.template.json` 中的 `custom-cn` 规则集从 binary 模式改为 source 模式，并保留 `route.rules` 中的 `custom-cn` 条目（缺少时在 `geoip-cn` 之后补上）；`<数据目录>` 通常为 `C:/Users/<你>/AppData/Roaming/ur-lan-proxy`，JSON 路径用正斜杠：

`route.rule_set` 改为：

```json
{
  "type": "local",
  "tag": "custom-cn",
  "format": "source",
  "path": "<数据目录>/rule-sets/custom-cn.json"
}
```

`route.rules` 保留/追加：

```json
{
  "rule_set": "custom-cn",
  "action": "route",
  "outbound": "direct"
}
```

`outbound` 建议只用 `direct`（自定义集合用于补直连，避免写不可移植的出站 tag）。旧安装遗留的 `custom-cn.srs` 可保留也可删除（source 模式下不再使用）。按上面的 `sing-box.exe check` 校验后执行 `urproxy.cmd off` / `urproxy.cmd on` 重启生效。

## 优选与钉住出口

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\select-exit.ps1" -TopPerCountry 2 -Countries JP,KR,TW,SG -Pace 13
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\pin-exit.ps1"
```

- `select-exit.ps1`：location id 从公开 API `/network/provider-locations` 动态查询（不硬编码）；对每个 location 取靠前的候选，经 `auth-client` 建临时 proxy，用 `curl.exe` 探测 `my-ip-info`、`gstatic` 延迟和 `speed.cloudflare.com` 3 MB 下载，随后 `remove-client`；结果写入 `select-results.json`。候选请求按 IPv4 能力筛选（`ip_family=v4-capable`）、优先官方 tier 较低的 provider；测速结束会打印账号当日流量余额。免费档同时只能有 1 个 active proxy：测速前会**先移除该账号现有 active proxy** 腾出名额，运行期间服务会短暂中断，随后紧接着运行 `pin-exit.ps1` 钉住新出口后恢复。
- `pin-exit.ps1`：默认从 `select-results.json` 存活候选中按（最小 `lat_ms`，再按 `-dl_mbps`）取第一；也可指定 `-ProviderId <provider_client_id>`。会先移除现有 active client，再 `auth-client` 钉住；渲染 `config.template.json` → `config.json`，写 `url.txt`、`selected-exit.json`（`selected_at` 为 `yyyy-MM-dd`）；运行 `sing-box check`；若本机 sing-box 在跑则重启。**不会打印令牌**。
- 如果安装时跳过了优选：补好 `api-key.txt` 后运行上面两条，再确认模式为本机（`urproxy set` 选 1）并 `urproxy on`。

## auto-exit（默认 dry-run）

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\auto-exit.ps1"
```

- 默认 **dry-run**：只探测、只写 `auto-exit.log` 与 `auto-exit-state.json`，不改配置。出现 `WOULD-SWITCH` 表示本可切换。
- 每轮经本地服务（`http://127.0.0.1:<PORT>`）探测 2 次 `https://cp.cloudflare.com/generate_204`，再直连 `url.txt` 中的代理 URL 探测 1 次。阈值与 Linux 版一致：直连 502/503 连续 3 轮快速判死；最近 3 轮成功率 < 30% 且至少 4 次请求慢死；单次 timeout/reset/EOF 不切；切换冷却 30 分钟；每小时最多 3 次；失败候选冷却 1 小时。
- 本地服务是否活跃按 `sing-box.pid` 对应进程是否存活判断；不活跃时记录 `service_down: ...` 并保存状态退出。
- stdout 最后一行输出 JSON 摘要（`kinds` / `secs` / `direct` / `direct_dead` / `trigger` / `dry_run` / `candidates`；服务不活跃时 `service_active:false`）。
- 加 `-Apply` 才会真正切换（移除现有 client → 候选 `auth-client` + 探测 → 写配置/URL/selected-exit → `sing-box check` → 重启本地 sing-box → 更新状态）。建议先观察 dry-run 日志确认误报率后再手动使用；不会自动常驻。

## 防火墙与安全说明

- 本机共享时 sing-box 监听 `0.0.0.0:<PORT>`，但路由规则只放行 `127.0.0.1/32` 与 `install.conf` 中的 `LAN_CIDR`，其余来源 `reject`。
- Windows 防火墙还需放行局域网入站 TCP `<PORT>`。管理员可在 PowerShell 执行：
  ```powershell
  New-NetFirewallRule -DisplayName 'ur-lan-proxy' -Direction Inbound -Action Allow -Protocol TCP -LocalPort <PORT> -RemoteAddress '<LAN_CIDR>'
  ```
  等价于 `urproxy share on` / `install.ps1` 自动添加的规则；关闭共享用 `urproxy share off` 或管理员执行 `Disable-NetFirewallRule -DisplayName 'ur-lan-proxy'`。
- 非管理员运行 `install.ps1` 或 `urproxy share` 不会失败：会打印需要在管理员 PowerShell 中执行的命令，配置文件的 `listen` 仍会切换。
- `api-key.txt`、`url.txt`、`config.json` 含凭据，等同密码；不要提交、上传网盘或发到聊天。泄露后在 ur.io 删除对应 proxy / 重置 API key。
- **不要把代理端口映射到公网。** 免费档 URnetwork 限额（30 GiB/天、1 个 active proxy 等）以服务方为准。

## 故障排查（独立服务端）

| 现象 | 检查/处理 |
|---|---|
| 安装报找不到模板/脚本 | 在项目完整的 `windows` 目录下运行 `install.cmd`（需要上级 `templates\config.template.json` 与 `scripts\*.ps1`） |
| 安装报 sing-box 版本不对 | 需要 ≥ 1.14 的 windows-amd64（推荐 1.14.x）；低于 1.14 会被拒绝；下载后重新运行 `install.ps1` 填写正确路径 |
| `urproxy on` 启动失败 | 查看 `%APPDATA%\ur-lan-proxy\sing-box.log`、`sing-box.stdout.log`；确认 `config.json` 已由 `pin-exit.ps1` 生成；确认 `install.conf` 的 `SING_BOX` 路径可执行；端口是否被占用：`netstat -ano \| findstr :<PORT>` |
| 本机代理端口不可达 | `urproxy status` 看进程/端口；检查是否被杀毒/安全软件拦截；看 sing-box 日志 |
| 局域网设备连不上 | 设备与 Windows 是否同一局域网；`urproxy status` 共享是否显示开启；`config.json` inbound `listen` 是否为 `0.0.0.0`；Windows 防火墙规则 `ur-lan-proxy` 是否生效（需管理员）；路由器是否开启 AP 隔离；设备代理填 `<Windows-IP>:<PORT>` |
| 共享开关提示不是管理员 | 按屏幕提示在管理员 PowerShell 执行 `New-NetFirewallRule` / `Disable-NetFirewallRule`；再次 `urproxy share on|off` 使配置生效 |
| CN 网站不通 | 检查 `rule-sets\geosite-cn.srs` / `geoip-cn.srs` 是否存在；手动运行 `update-rulesets.ps1` 并看 `update-rulesets.log` |
| 非 CN 网站不通 | 看 `auto-exit.log`；若出口失效，重新运行 `select-exit.ps1` + `pin-exit.ps1` |
| 规则集更新失败 | 看 `update-rulesets.log` 与网络（GitHub API/镜像）；脚本会保留旧规则集；稍后重试 |
| 某应用不走代理 | 应用可能不读系统代理，在应用内单独设 HTTP 代理 `127.0.0.1:<PORT>`（或远程模式 `<服务器IP>:<PORT>`） |
| 浏览器仍走旧设置 | 重启浏览器；Internet 选项 → 连接 → 局域网设置确认代理已开启 |

---

# B. 远程客户端模式（原功能）

适用：Windows 只做客户端，服务器是另一台运行 ur-lan-proxy 的机器（Linux 或另一台 Windows 独立服务端），二者在同一局域网。无需管理员权限。

## 配置与使用

```bat
urproxy set      交互选择 2 = 远程客户端，输入服务器 IP 与端口
urproxy on       开启（使用已保存配置；首次未配置时会先引导设置）
urproxy off      关闭
urproxy status   查看系统代理、环境变量与服务器可达性
```

- 非交互指定：
  ```bat
  urproxy set -ProxyHost <服务器IP> -ProxyPort <端口>
  urproxy on -ProxyHost <服务器IP> -ProxyPort <端口>
  ```
  给了 `-ProxyHost` 视为 remote 并保存。
- 旧版 `%APPDATA%\urproxy\config.json`（只有 `host` / `port`、没有 `mode`）自动视为 `remote`，行为与旧版一致。
- 首次运行 `urproxy on` 且没有配置时会提示选择模式与输入服务器信息；配置保存在 `%APPDATA%\urproxy\config.json`，下次直接生效。
- PowerShell 里若提示找不到 `urproxy`，用 `& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" on`（或 `.\urproxy.cmd on` / `.\urproxy.ps1 on`）；注意 PowerShell 中带引号的路径直接跟参数会报语法错误，必须在前面加 `&`；直接运行 `.ps1` 被策略拦截时用：
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File .\urproxy.ps1 on
  ```
- `urproxy share` 仅用于本机服务端（local）模式；remote 模式会提示不适用。

## 开启后改了什么

- **系统代理（Internet 选项 / WinINet，`HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`）**：
  `ProxyEnable=1`、`ProxyServer=<服务器IP>:<端口>`、`ProxyOverride=<local>;localhost;127.*;10.*;172.16.*;192.168.*;100.64.*`
  → 遵循系统代理的浏览器/应用（Chrome、Edge、Firefox 默认等）走代理；本地/内网/100 网段直连。
- **用户环境变量**：`HTTP_PROXY`、`HTTPS_PROXY` 指向代理，`NO_PROXY` 排除本地、内网与 `100.64.0.0/10`
  → 新开的 cmd/PowerShell/CLI 生效；已开的 cmd 需重开；在 PowerShell 里直接运行 `.\urproxy.ps1 on` 当前会话立即生效。
- CN 直连、内网与 `100.64.0.0/10` 直连由服务器上的 sing-box 分流兜底。
- 不读取系统代理/环境变量的后台服务不受影响。

## 验证

- `urproxy status`：系统代理显示 `开启  <服务器IP>:<端口>`，已保存的远程代理服务器显示 `可达`。
- 浏览器访问 `https://api.bringyour.com/my-ip-info` 应显示所选非 CN 出口；`https://myip.ipip.net` 应显示 CN IP（直连）。
- 新开终端：
  ```bat
  curl.exe -s -o NUL -w "%{http_code}\n" https://cp.cloudflare.com/generate_204
  ```
  应返回 `204`。

## 关闭 / 还原

- `urproxy off`：`ProxyEnable=0` 并清除上述用户环境变量。
- 图形界面还原：设置 → 网络和 Internet → 代理 → 手动设置代理 → 关闭。
- 删除已保存的配置：删除 `%APPDATA%\urproxy\config.json`（不影响 `%APPDATA%\ur-lan-proxy` 里的服务端数据）。

## 故障排查（远程客户端）

| 现象 | 检查 |
|---|---|
| `无法连接 <服务器IP>:<端口>` | Windows 与服务器是否同一局域网；`ping <服务器IP>`；服务器上 sing-box / 代理服务是否运行并监听端口；服务器防火墙是否放行局域网网段 → 代理端口/tcp（Linux 为 `ufw`，Windows 为 `ur-lan-proxy` 防火墙规则） |
| 服务器 IP 变了 | `urproxy set` 重新输入，或 `urproxy on -ProxyHost <新IP> -ProxyPort <端口>` |
| 某应用不走代理 | 该应用可能不读系统代理，需在应用内单独设 HTTP 代理 `<服务器IP>:<端口>` |
| 开启后本地/公司工具异常 | `urproxy off` 关闭；必要时管理员 cmd 执行 `netsh winhttp reset proxy` |
| 浏览器仍走旧设置 | 重启浏览器；或 Internet 选项 → 连接 → 局域网设置 确认已勾选手动代理 |
