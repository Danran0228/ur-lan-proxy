# ur-lan-proxy 运维手册

本手册中的 `<Ubuntu-IP>`、`<LAN-CIDR>`、`<PORT>` 是安装时人工输入的参数，记录在
`~/.config/ur-lan-proxy/install.conf`（600，不入库）。查看：

```bash
cat ~/.config/ur-lan-proxy/install.conf
```

## 1. 组成

| 路径 | 作用 |
|---|---|
| `~/.config/ur-lan-proxy/config.json` | sing-box 配置（mixed 入站 + CN 直连分流 + 上游出口），600 |
| `~/.config/ur-lan-proxy/config.template.json` | 安装时生成的模板（已填端口/网段/路径，server 待 pin） |
| `~/.config/ur-lan-proxy/install.conf` | 安装参数：LAN_IP / LAN_CIDR / PORT / SING_BOX / SELECT_COUNTRIES，600 |
| `~/.config/ur-lan-proxy/api-key.txt` | URnetwork 长期 API key，600，视同密码 |
| `~/.config/ur-lan-proxy/url.txt` | 当前上游 HTTPS 代理 URL（含令牌），600，视同密码 |
| `~/.config/ur-lan-proxy/selected-exit.json` | 当前钉住的 provider 记录（不含令牌），600 |
| `~/.config/ur-lan-proxy/select-results.json` | 最近一次优选的候选测速结果 |
| `~/.config/ur-lan-proxy/auto-exit.log` / `auto-exit-state.json` | 每 2 分钟 dry-run 探测的日志与状态 |
| `~/.config/ur-lan-proxy/rule-sets/*.srs` / `custom-cn.json` | geosite-cn / geoip-cn 规则集与 custom-cn 自定义规则集（`custom-cn.json` 为可编辑源文件） |
| `~/.config/ur-lan-proxy/update-rulesets.sh` / `.log` | 规则集更新脚本与日志 |
| `~/.config/ur-lan-proxy/custom-cn.py` | custom-cn 自定义规则集命令行维护工具（list/find/test/add/edit/delete） |
| `~/.config/ur-lan-proxy/urproxy.sh` | Ubuntu 本机开关函数（`~/.bashrc` source） |
| `~/.config/systemd/user/ur-lan-proxy.service` | sing-box 代理服务 |
| `~/.config/systemd/user/ur-ruleset-update.{service,timer}` | 每日规则集更新 |
| `~/.config/systemd/user/ur-exit-watch.{service,timer}` | 每 2 分钟出口健康探测（dry-run） |
| `~/.config/ur-lan-proxy/gateway-config.json` 等（若装了） | 可选网关模式（`gateway/`） |

## 2. 常用命令

```bash
# 服务状态 / 日志
systemctl --user status ur-lan-proxy.service
systemctl --user is-active ur-lan-proxy.service
journalctl --user -u ur-lan-proxy.service -n 50 --no-pager
ss -ltnp | grep <PORT>

# 改完 config.json 后：先校验再重启
sing-box check -c ~/.config/ur-lan-proxy/config.json
systemctl --user restart ur-lan-proxy.service

# 停止 / 启动 / 取消开机自启 / 恢复自启
systemctl --user stop ur-lan-proxy.service
systemctl --user start ur-lan-proxy.service
systemctl --user disable ur-lan-proxy.service
systemctl --user enable ur-lan-proxy.service

# 规则集：立即更新 / 查看定时器
~/.config/ur-lan-proxy/update-rulesets.sh
systemctl --user list-timers 'ur-*'
tail -5 ~/.config/ur-lan-proxy/update-rulesets.log

# 本机开关
urproxy on | off | status
tail -20 ~/.config/ur-lan-proxy/auto-exit.log
```

## 3. 更换固定出口 / 重新优选

1. 重新测速（会**先移除当前 active proxy** 再删除并重建临时 proxy，期间服务短暂中断；免费档同时只能 1 个 active proxy；测速后请紧接着运行 `pin-exit.py` 钉住新出口）：
   ```bash
   python3 ~/.config/ur-lan-proxy/select-exit.py --countries JP,KR,TW,SG --pace 13
   ```
   结果写入 `select-results.json`。候选请求按 IPv4 能力筛选（`ip_family=v4-capable`）、优先官方 tier 较低的 provider；测速结束会打印账号当日流量余额。
2. 钉住最佳候选（或指定 `--provider-id <provider_client_id>`）：
   ```bash
   python3 ~/.config/ur-lan-proxy/pin-exit.py
   ```
   会写入 `config.json`、`url.txt`、`selected-exit.json`，校验并重启服务。
3. 抽查分流（经代理）应分别返回 CN IP 与所选非 CN 出口：
   ```bash
   curl -x http://<Ubuntu-IP>:<PORT> https://myip.ipip.net
   curl -x http://<Ubuntu-IP>:<PORT> https://api.bringyour.com/my-ip-info
   ```

## 4. 自动出口健康检查

- `auto-exit.py` 把最近 3 轮（每轮 2 次经 sing-box 的探测）的成功率和直连 502/503 信号纳入判断；
  触发条件见脚本顶部注释；有冷却与失败候选冷却。
- 默认 dry-run：只写 `auto-exit.log`（出现 `WOULD-SWITCH` 表示本可切换）与 `auto-exit-state.json`。
- 启用自动切换需手动编辑 `~/.config/systemd/user/ur-exit-watch.service`，在 `ExecStart` 末尾加 `--apply`，然后 `systemctl --user daemon-reload && systemctl --user restart ur-exit-watch.timer`。启用前建议先观察几天日志确认误报率。

## 5. 常见变更

- **加站点特例**：编辑 `config.json` 的 `route.rules`（如某域名 `domain_suffix` 直连/走代理），`sing-box check` 后重启。
- **改端口**：重新运行 `./install.sh` 或手动改 `config.json` 的 `listen_port`、`install.conf` 的 `PORT`，同步 ufw/防火墙规则，重启服务；Windows/设备端要重新填端口。
- **改局域网网段 / IP**：重跑 `./install.sh` 或手动改 `config.json` 的 `source_ip_cidr`、`install.conf` 的 `LAN_CIDR`、ufw 规则；Windows 运行 `urproxy set` 更新 IP。
- **站点/网络诊断**：`journalctl --user -u ur-lan-proxy.service` 通常只显示 error；排查时临时把 `log.level` 改为 `debug` 后重启，用完改回。

## 6. 故障排查

| 现象 | 检查/处理 |
|---|---|
| 设备连不上 / 超时 | 是否同一局域网：`ping <Ubuntu-IP>`；`systemctl --user is-active ur-lan-proxy.service`；`ss -ltn \| grep <PORT>`；`ufw` 是否放行 `<LAN-CIDR> → <PORT>/tcp`：`sudo ufw status \| grep <PORT>` 或 `sudo ufw allow from <LAN-CIDR> to any port <PORT> proto tcp` |
| CN 网站不通 | 规则集是否存在：`ls -l ~/.config/ur-lan-proxy/rule-sets/`；跑 `update-rulesets.sh` 并看 `update-rulesets.log` |
| Google 等非 CN 不通 | 看 `auto-exit.log` 与 `journalctl --user -u ur-lan-proxy.service`；若出口 503/EOF，重跑 `select-exit.py` + `pin-exit.py` |
| 100 网段（Tailscale）不通 | 确认 `config.json` 有 `100.64.0.0/10 → direct` 规则；`urproxy` 的 `no_proxy` 已排除 100.64.0.0/10 |
| Ubuntu 本机自己不开代理 | 用 `urproxy on`；只想单条命令用 `curl -x http://127.0.0.1:<PORT>` |

## 7. 安全与限额

- 监听 `0.0.0.0:<PORT>`，sing-box 仅放行 `127.0.0.1/32` 与 `<LAN-CIDR>`，其余来源 reject；ufw 启用时需单独放行局域网网段。**不要在路由器把端口映射到公网。**
- 免费档 URnetwork：30 GiB/天（UTC 00:00 重置，不可累积）、1 个 active proxy、2 台 app 设备在线。
- `url.txt`、`api-key.txt`、`config.json` 含凭据（600），不入库、不外发；泄露后在 ur.io 删除对应 proxy / 重置 API key。
- 本机默认不走代理；`urproxy on` 才临时开启（终端环境 + GNOME 系统代理），`urproxy off` 关闭。

## 8. 全部停用 / 清理

```bash
./uninstall.sh            # 停用并删除用户级 unit，保留 ~/.config/ur-lan-proxy
./uninstall.sh --purge    # 再确认后删除整个配置目录
# 如装过网关模式：
sudo bash gateway/uninstall-gateway.sh
```


## 9. Windows 独立服务端（可选）

Windows 10/11 可用 PowerShell 5.1 直接运行服务端（不依赖 Python，不注册开机自启/服务/计划任务），
数据目录为 `%APPDATA%\ur-lan-proxy`，开关配置在 `%APPDATA%\urproxy\config.json`。安装与完整说明见 `windows/README.md`。

cmd：

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File windows\install.ps1
urproxy set                 :: 1 = 本机服务端 local；2 = 远程客户端 remote
urproxy on | off | status
urproxy share on | off      :: 仅 local：切换局域网共享（inbound listen 0.0.0.0 / 127.0.0.1）
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\update-rulesets.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\select-exit.ps1" -Countries JP,KR,TW,SG -Pace 13
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\pin-exit.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%APPDATA%\ur-lan-proxy\auto-exit.ps1"
```

PowerShell（带引号的完整路径必须以 `&` 调用）：

```powershell
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" set           # 1 = 本机服务端 local；2 = 远程客户端 remote
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" on            # off / status 同理
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share on      # 仅 local：开启局域网共享
& "$env:APPDATA\ur-lan-proxy\urproxy.cmd" share off     # 仅 local：关闭局域网共享
& "$env:APPDATA\ur-lan-proxy\update-rulesets.ps1"
& "$env:APPDATA\ur-lan-proxy\select-exit.ps1" -Countries JP,KR,TW,SG -Pace 13
& "$env:APPDATA\ur-lan-proxy\pin-exit.ps1"
& "$env:APPDATA\ur-lan-proxy\auto-exit.ps1"
```

- 防火墙规则名 `ur-lan-proxy`：管理员权限下安装或 `urproxy share on` 自动放行入站 TCP `<PORT>`（来源 `<LAN_CIDR>`）；非管理员按提示在管理员 PowerShell 执行等价命令。
- `auto-exit.ps1` 默认 dry-run，日志 `auto-exit.log` / 状态 `auto-exit-state.json`；`-Apply` 才真正切换。
- 日志：`sing-box.log`、`update-rulesets.log`、`auto-exit.log`；凭据文件 `api-key.txt` / `url.txt` / `config.json` 视同密码。


## 10. 自定义分流规则集 custom-cn

`geosite-cn` / `geoip-cn` 之外，可用自定义规则集补漏网域名/IP，默认空集合；`config.json` 以 source 模式直接引用可编辑的 `custom-cn.json`（无需编译），并在路由中走 `direct`（不覆盖官方规则集）。

- 源文件：`~/.config/ur-lan-proxy/rule-sets/custom-cn.json`（首次安装/首次更新时自动创建，不会覆盖已编辑内容）。格式示例（`domain` / `domain_suffix` / `ip_cidr` 分别放在不同的 rule 对象里，不要混用）：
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
- 命令行维护（Linux，脚本安装为 `~/.config/ur-lan-proxy/custom-cn.py`；Windows 见 `windows/README.md`）：
  ```bash
  python3 ~/.config/ur-lan-proxy/custom-cn.py list
  python3 ~/.config/ur-lan-proxy/custom-cn.py list --type domain
  python3 ~/.config/ur-lan-proxy/custom-cn.py find example
  python3 ~/.config/ur-lan-proxy/custom-cn.py test example.com
  python3 ~/.config/ur-lan-proxy/custom-cn.py add domain_suffix example.com
  python3 ~/.config/ur-lan-proxy/custom-cn.py add ip_cidr 203.0.113.0/24
  python3 ~/.config/ur-lan-proxy/custom-cn.py edit domain_suffix example.com example.net
  python3 ~/.config/ur-lan-proxy/custom-cn.py delete domain_suffix example.net
  ```
  类型 `type` 为 `domain` / `domain_suffix` / `domain_keyword` / `ip_cidr`；`edit` 别名 `modify`，`delete` 别名 `rm` / `remove`；`test` 用 `sing-box rule-set match -f source` 只读检查，命中返回 0、未命中返回 1；`list` / `find` / `test` 均为只读。`--help` 查看帮助。
  写操作（`add` / `edit` / `delete`）会自动执行 `sing-box check -c ~/.config/ur-lan-proxy/config.json`：失败时打印 sing-box 错误摘要、恢复原 `custom-cn.json` 并退出非 0（不重启）；成功后自动重启 `ur-lan-proxy.service`，重启失败时 JSON 保持新内容并提示手动重启（退出非 0）。重复 `add` 与相同值的 `edit` 为幂等提示（退出码 0，不写文件、不重启）。
- 修改后校验并生效（source 模式无需编译）：
  ```bash
  /usr/bin/sing-box check -c ~/.config/ur-lan-proxy/config.json
  systemctl --user restart ur-lan-proxy.service
  ```
  仅修改 `custom-cn.json` 时配置内容未变，校验通过后直接重启服务即可；使用 `urpro` 的机器可运行 `urpro apply` 重新渲染配置并校验/重启。
- 已有安装升级：将 `config.json` / `config.template.json` 中的 `custom-cn` 规则集从 binary 模式改为 source 模式（`<BASE>` 为数据目录实际路径），并保留 `route.rules` 中的 `custom-cn` 条目（缺少时在 `geoip-cn` 之后补上），然后校验并重启：
  `route.rule_set` 改为：
  ```json
  {
    "type": "local",
    "tag": "custom-cn",
    "format": "source",
    "path": "<BASE>/rule-sets/custom-cn.json"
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
  `outbound` 建议只用 `direct`（自定义集合用于补直连，避免写不可移植的出站 tag）。旧安装遗留的 `custom-cn.srs` 可保留也可删除（source 模式下不再使用）。
- 每日自动更新脚本仍会更新官方 `geosite-cn.srs` / `geoip-cn.srs`：不会覆盖自定义源文件，源文件不存在时创建默认空集合；替换官方规则集前会先校验 `custom-cn.json`，非法时记录 `FAIL custom-cn source invalid (kept old)` 并报错退出，已安装的官方规则集保持不变。
- 可选网关模式：重新运行 `gateway/install-gateway.sh` 会把 proxy home 的 `rule-sets/custom-cn.json` 同步到 `/etc/ur-gateway/rule-sets/custom-cn.json`（必要时创建默认空源文件）。
