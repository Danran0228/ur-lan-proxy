# install.ps1 — ur-lan-proxy Windows 独立服务端交互式安装（PowerShell 5.1）
# 所有必填参数在运行时由人工输入；不写入令牌到日志，不注册任何开机自启/服务/计划任务。
# 用法: windows\install.cmd 或 powershell -NoProfile -ExecutionPolicy Bypass -File windows\install.ps1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\common.ps1')
Initialize-UrTls

function Read-WithDefault {
    param([string]$Prompt, [string]$Default = '')
    if ($Default) {
        $ans = Read-Host "$Prompt [$Default]"
    } else {
        $ans = Read-Host $Prompt
    }
    if ([string]::IsNullOrWhiteSpace($ans)) { return $Default }
    return $ans.Trim()
}

function Ask-YesNo {
    param([string]$Prompt, [bool]$Default = $true)
    if ($Default) { $hint = 'Y/n' } else { $hint = 'y/N' }
    $ans = Read-Host "$Prompt [$hint]"
    if ([string]::IsNullOrWhiteSpace($ans)) { return $Default }
    $a = $ans.Trim().ToLowerInvariant()
    if ($a -eq 'y' -or $a -eq 'yes') { return $true }
    return $false
}

function Test-IPv4 {
    param([string]$Value)
    if ($Value -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') { return $false }
    for ($i = 1; $i -le 4; $i++) {
        $n = [int]$Matches[$i]
        if ($n -lt 0 -or $n -gt 255) { return $false }
    }
    return $true
}

function Test-Cidr {
    param([string]$Value)
    if ($Value -notmatch '^([^/]+)/(\d{1,2})$') { return $false }
    $prefix = [int]$Matches[2]
    if ($prefix -lt 0 -or $prefix -gt 32) { return $false }
    return (Test-IPv4 -Value $Matches[1])
}

function Get-DefaultCidr {
    param([string]$Address)
    if ($Address -match '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.\d{1,3}$') {
        return "$($Matches[1]).$($Matches[2]).$($Matches[3]).0/24"
    }
    return ''
}

function Detect-LanIPv4 {
    try {
        $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object RouteMetric, InterfaceMetric)
        foreach ($r in $routes) {
            $ip = Get-NetIPAddress -InterfaceIndex $r.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
                Select-Object -First 1
            if ($null -ne $ip) { return [string]$ip.IPAddress }
        }
    } catch { }
    try {
        $addrs = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName())
        foreach ($a in $addrs) {
            if ($a.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                $s = $a.IPAddressToString
                if ($s -notlike '127.*' -and $s -notlike '169.254.*') { return $s }
            }
        }
    } catch { }
    return ''
}

function Read-ApiKeyFromConsole {
    param([string]$Prompt)
    $sec = Read-Host $Prompt -AsSecureString
    $bstr = [IntPtr]::Zero
    try {
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        return [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        if ($bstr -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
}

function Invoke-ChildScript {
    param([string]$ScriptPath, [string[]]$ScriptArgs = @())
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath @ScriptArgs | Out-Host
    $code = $LASTEXITCODE
    if ($null -eq $code) { $code = 0 }
    return [int]$code
}

$baseDir = Get-UrBaseDir
$projectRoot = Split-Path -Parent $PSScriptRoot
$tplSrc = Join-Path (Join-Path $projectRoot 'templates') 'config.template.json'
$customTplSrc = Join-Path (Join-Path $projectRoot 'templates') 'custom-cn.template.json'
$srcUrproxyPs1 = Join-Path $PSScriptRoot 'urproxy.ps1'
$srcUrproxyCmd = Join-Path $PSScriptRoot 'urproxy.cmd'
$srcScriptsDir = Join-Path $PSScriptRoot 'scripts'

Write-Host '=== ur-lan-proxy Windows 独立服务端安装 ==='
if (-not (Test-Path -LiteralPath $tplSrc)) {
    Write-Host "错误：找不到配置模板 $tplSrc（请在项目的 windows 目录内运行安装脚本）。" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $customTplSrc)) {
    Write-Host "错误：找不到自定义规则集模板 $customTplSrc（请在项目的 windows 目录内运行安装脚本）。" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $srcUrproxyPs1) -or -not (Test-Path -LiteralPath $srcUrproxyCmd) -or -not (Test-Path -LiteralPath $srcScriptsDir)) {
    Write-Host "错误：windows 目录不完整（需要 urproxy.ps1、urproxy.cmd、scripts\*.ps1）。" -ForegroundColor Red
    exit 1
}

# ---------- 1. 收集参数（人工输入） ----------
$defaultIp = Detect-LanIPv4
$lanIp = ''
do {
    $lanIp = Read-WithDefault '本机局域网 IPv4（局域网设备将用它连接代理）' $defaultIp
    if (-not (Test-IPv4 -Value $lanIp)) { Write-Host 'IPv4 格式不对，请重新输入。' }
} while (-not (Test-IPv4 -Value $lanIp))

$defaultCidr = Get-DefaultCidr -Address $lanIp
$lanCidr = ''
do {
    $lanCidr = Read-WithDefault '允许访问代理的局域网网段（CIDR）' $defaultCidr
    if (-not (Test-Cidr -Value $lanCidr)) { Write-Host '网段格式不对（应类似 192.168.1.0/24），请重新输入。' }
} while (-not (Test-Cidr -Value $lanCidr))

$port = 0
do {
    $portStr = Read-WithDefault '代理监听端口' '7890'
    $tmpPort = 0
    if ([int]::TryParse($portStr, [ref]$tmpPort) -and $tmpPort -ge 1 -and $tmpPort -le 65535) {
        $port = $tmpPort
    } else {
        Write-Host '端口无效（应为 1-65535），请重新输入。'
    }
} while ($port -lt 1)

$singBox = ''
$foundSb = Resolve-UrSingBoxPath -InputPath 'sing-box'
if (-not $foundSb) { $foundSb = Resolve-UrSingBoxPath -InputPath 'sing-box.exe' }
$defaultSbText = ''
if ($foundSb) { $defaultSbText = $foundSb }
while ($true) {
    $sbInput = Read-WithDefault 'sing-box.exe 路径（可输入 sing-box 从 PATH 查找；建议 >= 1.14，推荐 1.14.x）' $defaultSbText
    $resolvedSb = Resolve-UrSingBoxPath -InputPath $sbInput
    if (-not $resolvedSb) {
        Write-Host "找不到可执行文件：$sbInput，请重新输入。"
        continue
    }
    $ver = Get-UrSingBoxVersion -SingBox $resolvedSb
    if (-not $ver) {
        Write-Host "提示：无法执行或无法识别版本：$resolvedSb（继续使用，未经验证）。"
    } else {
        $verMatch = [regex]::Match($ver, '^(\d+)\.(\d+)')
        if (-not $verMatch.Success) {
            Write-Host "提示：无法解析 sing-box 版本：$ver（继续使用，未经验证）。"
        } else {
            $verMajor = [int]$verMatch.Groups[1].Value
            $verMinor = [int]$verMatch.Groups[2].Value
            if ($verMajor -lt 1 -or ($verMajor -eq 1 -and $verMinor -lt 14)) {
                Write-Host "提示：检测到 sing-box 版本 $ver，低于 1.14（未经验证，继续使用）。"
            } elseif ($verMajor -ne 1 -or $verMinor -ne 14) {
                Write-Host "提示：检测到 sing-box 版本 $ver，非 1.14.x（未经验证，继续使用）。"
            }
        }
    }
    $singBox = $resolvedSb
    if ($ver) {
        Write-Host "使用 sing-box：$singBox（版本 $ver）"
    } else {
        Write-Host "使用 sing-box：$singBox"
    }
    break
}

$apiKey = ''
$existingKeyPath = Join-Path $baseDir 'api-key.txt'
if (Test-Path -LiteralPath $existingKeyPath) {
    $existingKey = ''
    try { $existingKey = [System.IO.File]::ReadAllText($existingKeyPath, [System.Text.Encoding]::UTF8).Trim() } catch { }
    if ($existingKey) {
        if (Ask-YesNo '检测到已有 api-key.txt，继续使用？' $true) {
            $apiKey = $existingKey
        }
    }
}
if (-not $apiKey) {
    $apiKey = Read-ApiKeyFromConsole 'URnetwork 长期 API key（urn_...，输入不回显，可留空跳过）'
    if ($apiKey) { $apiKey = $apiKey.Trim() }
}
if (-not $apiKey) {
    if (-not (Ask-YesNo '未输入 API key：仍继续安装（不生成 config.json，稍后可手动补）？' $true)) {
        Write-Host '已取消安装。'
        exit 1
    }
}

$selectCountries = Read-WithDefault '出口优选候选位置（逗号分隔）' 'JP,KR,TW,SG'
$selectCountries = (($selectCountries.Split(',') | ForEach-Object { $_.Trim().ToUpperInvariant() } | Where-Object { $_ }) -join ',')
if (-not $selectCountries) { $selectCountries = 'JP,KR,TW,SG' }

# ---------- 2. 复制脚本与渲染模板 ----------
Write-Host '--- 写入脚本、配置模板与安装参数'
New-Item -ItemType Directory -Path $baseDir -Force | Out-Null
$ruleSetsDir = Join-Path $baseDir 'rule-sets'
New-Item -ItemType Directory -Path $ruleSetsDir -Force | Out-Null

$customSrc = Join-Path $ruleSetsDir 'custom-cn.json'
if (-not (Test-Path -LiteralPath $customSrc)) {
    Copy-Item -LiteralPath $customTplSrc -Destination $customSrc -Force
}

Copy-Item -LiteralPath $srcUrproxyPs1 -Destination (Join-Path $baseDir 'urproxy.ps1') -Force
Copy-Item -LiteralPath $srcUrproxyCmd -Destination (Join-Path $baseDir 'urproxy.cmd') -Force
foreach ($scriptFile in @(Get-ChildItem -LiteralPath $srcScriptsDir -Filter '*.ps1' -File)) {
    Copy-Item -LiteralPath $scriptFile.FullName -Destination (Join-Path $baseDir $scriptFile.Name) -Force
}

$tplText = [System.IO.File]::ReadAllText($tplSrc, [System.Text.Encoding]::UTF8)
$baseForJson = $baseDir.Replace('\', '/')
$tplText = $tplText.Replace('__PORT__', [string]$port).Replace('__LAN_CIDR__', $lanCidr).Replace('__BASE__', $baseForJson)
$checkText = $tplText.Replace('__SERVER__', 'example.com').Replace('__SERVER_PORT__', '443')
try {
    $null = $checkText | ConvertFrom-Json
} catch {
    Write-Host ("错误：渲染后的配置模板不是合法 JSON：" + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
Write-UrText -Path (Join-Path $baseDir 'config.template.json') -Text $tplText

$confLines = @(
    ('LAN_IP="' + $lanIp + '"'),
    ('LAN_CIDR="' + $lanCidr + '"'),
    ('PORT="' + $port + '"'),
    ('SING_BOX="' + $singBox + '"'),
    ('SELECT_COUNTRIES="' + $selectCountries + '"')
)
Write-UrText -Path (Join-Path $baseDir 'install.conf') -Text (($confLines -join "`r`n") + "`r`n")

if ($apiKey) {
    Write-UrText -Path (Join-Path $baseDir 'api-key.txt') -Text ($apiKey + "`n")
}

# ---------- 3. 首次规则集 ----------
$rsSite = Join-Path $ruleSetsDir 'geosite-cn.srs'
$rsIp = Join-Path $ruleSetsDir 'geoip-cn.srs'
$rsCustom = Join-Path $ruleSetsDir 'custom-cn.json'
$needRules = $false
if (-not (Test-Path -LiteralPath $rsSite) -or (Get-Item -LiteralPath $rsSite).Length -eq 0) { $needRules = $true }
if (-not (Test-Path -LiteralPath $rsIp) -or (Get-Item -LiteralPath $rsIp).Length -eq 0) { $needRules = $true }
if (-not (Test-Path -LiteralPath $rsCustom) -or (Get-Item -LiteralPath $rsCustom).Length -eq 0) { $needRules = $true }
if ($needRules) {
    Write-Host '首次安装：下载并编译 CN 分流规则集（需要访问 GitHub API/镜像，可能要 1-2 分钟）...'
    $rc = Invoke-ChildScript -ScriptPath (Join-Path $baseDir 'update-rulesets.ps1')
    if ($rc -ne 0) {
        Write-Warning "规则集下载失败（退出码 $rc），可稍后手动运行 $(Join-Path $baseDir 'update-rulesets.ps1')"
    }
}

# ---------- 4. 出口优选与钉住（可选） ----------
if ($apiKey) {
    if (Ask-YesNo '现在运行出口优选并钉住最佳固定出口？（免费档 1 个 active proxy；耗时数分钟，期间服务会短暂中断）' $true) {
        Write-Host '--- 运行出口优选（select-exit.ps1）...'
        $rc = Invoke-ChildScript -ScriptPath (Join-Path $baseDir 'select-exit.ps1') -ScriptArgs @('-Countries', $selectCountries, '-Pace', '13')
        if ($rc -ne 0) { Write-Warning '优选脚本失败，继续后续步骤' }
        Write-Host '--- 钉住最佳固定出口（pin-exit.ps1）...'
        $rc = Invoke-ChildScript -ScriptPath (Join-Path $baseDir 'pin-exit.ps1')
        if ($rc -ne 0) { Write-Warning '钉住脚本失败；可稍后运行 pin-exit.ps1' }
    }
}

# ---------- 5. 防火墙 ----------
Write-Host '--- 防火墙规则'
[void](Set-UrFirewallRule -Action 'on' -Port $port -LanCidr $lanCidr)

# ---------- 6. 汇总（不注册任何开机自启/服务/计划任务） ----------
Write-Host ''
Write-Host '=== 安装完成 ==='
Write-Host "数据目录：$baseDir"
Write-Host "局域网设备代理：${lanIp}:${port}（HTTP/SOCKS，无认证；仅允许来源 $lanCidr）"
if (Test-Path -LiteralPath (Join-Path $baseDir 'config.json')) {
    Write-Host '配置 config.json 已生成。'
} else {
    Write-Host "尚未生成 config.json：请运行 `"$baseDir\pin-exit.ps1`"（需要 API key；或重新运行 install.ps1 并选择出口优选）。"
}
Write-Host '本机开关（可把数据目录加入用户 PATH 后直接用 urproxy，否则用完整路径）：'
Write-Host "  `"$baseDir\urproxy.cmd`" on | off | status | set"
Write-Host "  `"$baseDir\urproxy.cmd`" share on | off"
Write-Host "  PowerShell: & `"$baseDir\urproxy.cmd`" on | off | status | set"
Write-Host '  urproxy set 交互选择：1 = 本机服务端（local），2 = 远程客户端（remote）'
Write-Host "更新规则集：powershell -NoProfile -ExecutionPolicy Bypass -File `"$baseDir\update-rulesets.ps1`""
Write-Host ('探测（默认 dry-run）：powershell -NoProfile -ExecutionPolicy Bypass -File "' + $baseDir + '\auto-exit.ps1"')
Write-Host '未注册任何开机自启、服务或计划任务；需要时手动运行 urproxy on，关闭用 urproxy off。'
Write-Host '验证：urproxy status；curl.exe -s -o NUL -w "%{http_code}\n" https://cp.cloudflare.com/generate_204'
