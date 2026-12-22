# urproxy.ps1 — URnetwork 代理 Windows 统一开关（本机服务端 / 远程客户端）
# 用法: urproxy on | off | status | set | share on | share off
# 配置: %APPDATA%\urproxy\config.json（{ mode: "local"|"remote", host, port }）；
#       旧配置只有 host/port 时视为 remote，保持原客户端行为。
# 数据目录: %APPDATA%\ur-lan-proxy（可用环境变量 UR_LAN_PROXY_DIR 覆盖，便于测试）。
# 可选非交互参数: -ProxyHost <IP> -ProxyPort <端口>（给了 host 视为 remote）。
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('on', 'off', 'status', 'set', 'share')]
    [string]$Action = 'status',

    [Parameter(Position = 1)]
    [string]$ShareAction,

    [string]$ProxyHost,
    [int]$ProxyPort = 0
)

$ErrorActionPreference = 'Stop'

$appData = $env:APPDATA
if (-not $appData) { $appData = [System.IO.Path]::GetTempPath() }
$base = $env:UR_LAN_PROXY_DIR
if (-not $base) { $base = Join-Path $appData 'ur-lan-proxy' }
$configPath  = Join-Path (Join-Path $appData 'urproxy') 'config.json'
$regPath     = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$proxyBypass = '<local>;localhost;127.*;10.*;172.16.*;192.168.*;100.64.*'
$noProxyList = 'localhost,127.0.0.1,::1,.local,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12,100.64.0.0/10,169.254.0.0/16'

if (-not ('UrProxy.Native' -as [type])) {
    Add-Type -Namespace UrProxy -Name Native -MemberDefinition @'
[DllImport("wininet.dll", SetLastError = true)]
public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);

[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
}

function Write-TextNoBom {
    param([string]$Path, [string]$Text = '')
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Get-ConfValue {
    param([string]$Name, [string]$Default = '')
    $conf = Join-Path $base 'install.conf'
    if (-not (Test-Path -LiteralPath $conf)) { return $Default }
    try {
        foreach ($line in [System.IO.File]::ReadAllLines($conf, [System.Text.Encoding]::UTF8)) {
            $trim = $line.Trim()
            if ($trim.StartsWith($Name + '=')) {
                $val = $trim.Substring($Name.Length + 1).Trim()
                $val = $val.Trim([char[]]@('"', "'"))
                return $val
            }
        }
    } catch { }
    return $Default
}

function Get-InstallPort {
    $s = Get-ConfValue -Name 'PORT' -Default ''
    $port = 0
    if ([int]::TryParse($s, [ref]$port) -and $port -ge 1 -and $port -le 65535) { return $port }
    return 0
}

function Update-WinInet {
    # 通知系统和已运行的 WinINet 程序重新读取代理设置
    [UrProxy.Native]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0) | Out-Null  # INTERNET_OPTION_SETTINGS_CHANGED
    [UrProxy.Native]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0) | Out-Null  # INTERNET_OPTION_REFRESH
}

function Update-EnvironmentBroadcast {
    # 通知资源管理器环境变量已变化，新开的终端能拿到新变量
    $result = [UIntPtr]::Zero
    [UrProxy.Native]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 0x0002, 5000, [ref]$result) | Out-Null
}

function Get-SavedConfig {
    if (-not (Test-Path -LiteralPath $configPath)) { return $null }
    try {
        $c = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $mode = 'remote'
        if ($c.PSObject.Properties.Name -contains 'mode' -and $c.mode) {
            $mode = ([string]$c.mode).Trim().ToLowerInvariant()
        }
        if ($mode -ne 'local' -and $mode -ne 'remote') { $mode = 'remote' }
        $h = ''
        if ($c.PSObject.Properties.Name -contains 'host' -and $null -ne $c.host) { $h = [string]$c.host }
        $p = 0
        if ($c.PSObject.Properties.Name -contains 'port') {
            try { $p = [int]$c.port } catch { $p = 0 }
        }
        if ($mode -eq 'local') {
            if ([string]::IsNullOrWhiteSpace($h)) { $h = '127.0.0.1' }
            if ($p -le 0) { $p = Get-InstallPort }
        }
        if (-not [string]::IsNullOrWhiteSpace($h) -and $p -ge 1 -and $p -le 65535) {
            return [pscustomobject]@{ Mode = $mode; HostName = $h; Port = $p }
        }
    } catch { }
    return $null
}

function Save-Config {
    param([string]$Mode, [string]$HostName, [int]$Port)
    $obj = [ordered]@{ mode = $Mode; host = $HostName; port = $Port }
    $json = ConvertTo-Json -InputObject $obj -Depth 10
    Write-TextNoBom -Path $configPath -Text ($json + "`n")
    return [pscustomobject]@{ Mode = $Mode; HostName = $HostName; Port = $Port }
}

function Get-ProxyRegistry {
    $reg = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
    $enabled = 0
    $server = ''
    if ($reg -and ($reg.PSObject.Properties.Name -contains 'ProxyEnable')) { $enabled = [int]$reg.ProxyEnable }
    if ($reg -and ($reg.PSObject.Properties.Name -contains 'ProxyServer')) { $server = [string]$reg.ProxyServer }
    return [pscustomobject]@{ Enabled = $enabled; Server = $server }
}

function Set-UserEnv {
    param([bool]$Enable, [string]$ProxyUrl)
    foreach ($name in 'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY') {
        if ($Enable) {
            if ($name -eq 'NO_PROXY') { $val = $noProxyList } else { $val = $ProxyUrl }
            [Environment]::SetEnvironmentVariable($name, $val, 'User')
            Set-Item -Path "Env:$name" -Value $val
        } else {
            [Environment]::SetEnvironmentVariable($name, $null, 'User')
            Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
        }
    }
    Update-EnvironmentBroadcast
}

function Enable-SystemProxy {
    param([string]$ProxyServer, [string]$ProxyUrl)
    if (-not (Test-Path $regPath)) { New-Item -Path $regPath -Force | Out-Null }
    New-ItemProperty -Path $regPath -Name ProxyServer -PropertyType String -Value $ProxyServer -Force | Out-Null
    New-ItemProperty -Path $regPath -Name ProxyOverride -PropertyType String -Value $proxyBypass -Force | Out-Null
    New-ItemProperty -Path $regPath -Name ProxyEnable -PropertyType DWord -Value 1 -Force | Out-Null
    Update-WinInet
    Set-UserEnv -Enable $true -ProxyUrl $ProxyUrl
}

function Disable-SystemProxy {
    if (Test-Path $regPath) {
        New-ItemProperty -Path $regPath -Name ProxyEnable -PropertyType DWord -Value 0 -Force | Out-Null
    }
    Update-WinInet
    Set-UserEnv -Enable $false -ProxyUrl ''
}

function Test-ProxyPort {
    param([string]$TargetHost, [int]$TargetPort, [int]$TimeoutMs = 2000)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($TargetHost, $TargetPort)
        if ($task.Wait($TimeoutMs) -and $client.Connected) { return $true }
        return $false
    } catch {
        return $false
    } finally {
        try { $client.Close() } catch { }
    }
}

function Wait-ProxyPort {
    param([int]$Port, [int]$TimeoutSeconds = 10)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        if (Test-ProxyPort -TargetHost '127.0.0.1' -TargetPort $Port -TimeoutMs 800) { return $true }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Resolve-ExePath {
    param([string]$InputPath)
    if ([string]::IsNullOrWhiteSpace($InputPath)) { return $null }
    $p = $InputPath.Trim().Trim('"')
    if (Test-Path -LiteralPath $p -PathType Leaf) { return (Resolve-Path -LiteralPath $p).Path }
    $cmd = Get-Command $p -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    if (-not $p.EndsWith('.exe')) {
        $cmd = Get-Command ($p + '.exe') -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { return $cmd.Source }
    }
    return $null
}

function Find-LocalSingBox {
    if ($env:SING_BOX) { return $env:SING_BOX }
    $conf = Get-ConfValue -Name 'SING_BOX' -Default ''
    if ($conf) { return $conf }
    $cmd = Get-Command 'sing-box' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) {
        $cmd = Get-Command 'sing-box.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if ($cmd) { return $cmd.Source }
    return 'sing-box'
}

function Test-SingBoxProcess {
    param([int]$ProcessId)
    if ($ProcessId -le 0) { return $false }
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $proc) { return $false }
    if ($proc.ProcessName -like 'sing-box*') { return $true }
    try {
        $leaf = ''
        if ($proc.Path) { $leaf = Split-Path -Leaf $proc.Path }
        if ($leaf -like 'sing-box*.exe') { return $true }
        $sb = Resolve-ExePath (Find-LocalSingBox)
        if ($sb -and $proc.Path -and ([System.IO.Path]::GetFullPath($proc.Path) -ieq [System.IO.Path]::GetFullPath($sb))) { return $true }
    } catch { }
    return $false
}

function Get-LocalProxyPid {
    $pidFile = Join-Path $base 'sing-box.pid'
    if (-not (Test-Path -LiteralPath $pidFile)) { return 0 }
    try {
        $raw = [System.IO.File]::ReadAllText($pidFile, [System.Text.Encoding]::UTF8).Trim()
        $procId = 0
        if (-not [int]::TryParse($raw, [ref]$procId)) { return 0 }
        if ($procId -le 0) { return 0 }
        if (-not (Test-SingBoxProcess -ProcessId $procId)) { return 0 }
        return $procId
    } catch {
        return 0
    }
}

function Stop-LocalProxy {
    $pidFile = Join-Path $base 'sing-box.pid'
    $procId = Get-LocalProxyPid
    $ok = $true
    if ($procId -gt 0) {
        try {
            Stop-Process -Id $procId -Force -ErrorAction Stop
        } catch {
            $ok = $false
        }
        if ($ok) {
            for ($i = 0; $i -lt 30; $i++) {
                if (-not (Test-SingBoxProcess -ProcessId $procId)) { break }
                Start-Sleep -Milliseconds 100
            }
            if (Test-SingBoxProcess -ProcessId $procId) { $ok = $false }
        }
    }
    if ($ok -and (Test-Path -LiteralPath $pidFile)) {
        try { Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue } catch { }
    }
    return $ok
}

function Start-LocalProxy {
    param([int]$Port)
    $running = Get-LocalProxyPid
    if ($running -gt 0) {
        $ready = Wait-ProxyPort -Port $Port -TimeoutSeconds 5
        $runErr = ''
        if (-not $ready) { $runErr = "本机 sing-box 已在运行（PID $running）但端口 127.0.0.1:$Port 不可达，请查看 $(Join-Path $base 'sing-box.log')" }
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $true; Ok = $ready; Pid = $running; Exited = $false; Error = $runErr }
    }
    $cfgPath = Join-Path $base 'config.json'
    if (-not (Test-Path -LiteralPath $cfgPath)) {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = "缺少配置文件 $cfgPath，请先完成 install.ps1 / pin-exit.ps1" }
    }
    $sbRaw = Find-LocalSingBox
    $sb = Resolve-ExePath $sbRaw
    if (-not $sb) {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = "找不到可执行的 sing-box：$sbRaw（检查 $base\install.conf 的 SING_BOX）" }
    }
    $logFile = Join-Path $base 'sing-box.log'
    $outFile = Join-Path $base 'sing-box.stdout.log'
    $pidFile = Join-Path $base 'sing-box.pid'
    $argLine = 'run -c "' + $cfgPath + '"'
    try {
        $proc = Start-Process -FilePath $sb -ArgumentList $argLine -WorkingDirectory $base -WindowStyle Hidden -RedirectStandardOutput $outFile -RedirectStandardError $logFile -PassThru
    } catch {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = ('启动 sing-box 失败：' + $_.Exception.Message) }
    }
    if ($null -eq $proc -or $proc.Id -le 0) {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = '启动 sing-box 失败：未返回进程 ID' }
    }
    Write-TextNoBom -Path $pidFile -Text ([string]$proc.Id + "`n")
    $deadline = (Get-Date).AddSeconds(10)
    $exited = $false
    $ready = $false
    do {
        if (Test-ProxyPort -TargetHost '127.0.0.1' -TargetPort $Port -TimeoutMs 800) { $ready = $true; break }
        try { if ($proc.HasExited) { $exited = $true; break } } catch { }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    if ($exited) {
        $tail = ''
        try { $tail = (Get-Content -LiteralPath $logFile -Tail 5 -ErrorAction SilentlyContinue | Out-String).Trim() } catch { }
        if (Test-Path -LiteralPath $pidFile) { Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue }
        return [pscustomobject]@{ Started = $true; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $true; Error = "sing-box 启动后退出：$tail" }
    }
    $err = ''
    if (-not $ready) { $err = "等待端口 127.0.0.1:$Port 超时（进程 PID $($proc.Id) 仍在运行，请查看 $logFile）" }
    return [pscustomobject]@{ Started = $true; AlreadyRunning = $false; Ok = $ready; Pid = $proc.Id; Exited = $false; Error = $err }
}

function Restart-LocalProxy {
    param([int]$Port)
    $running = Get-LocalProxyPid
    if ($running -le 0) {
        return [pscustomobject]@{ Ok = $true; Pid = 0; Error = '' }
    }
    if (-not (Stop-LocalProxy)) {
        return [pscustomobject]@{ Ok = $false; Pid = 0; Error = '无法停止旧的 sing-box 进程' }
    }
    Start-Sleep -Milliseconds 200
    $start = Start-LocalProxy -Port $Port
    return [pscustomobject]@{ Ok = $start.Ok; Pid = $start.Pid; Error = $start.Error }
}

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Set-FirewallRule {
    param([ValidateSet('on', 'off')][string]$RuleAction, [int]$Port, [string]$LanCidr)
    $ruleName = 'ur-lan-proxy'
    if (-not (Test-IsAdmin)) {
        if ($RuleAction -eq 'on') {
            Write-Host '防火墙：当前不是管理员，未自动添加规则。请以管理员身份打开 PowerShell 执行：'
            Write-Host "  Remove-NetFirewallRule -DisplayName '$ruleName' -ErrorAction SilentlyContinue; New-NetFirewallRule -DisplayName '$ruleName' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress '$LanCidr'"
        } else {
            Write-Host '防火墙：当前不是管理员，未禁用规则。如需禁用，请以管理员身份打开 PowerShell 执行：'
            Write-Host "  Disable-NetFirewallRule -DisplayName '$ruleName' -ErrorAction SilentlyContinue"
        }
        return $false
    }
    try {
        if ($RuleAction -eq 'on') {
            if (-not $LanCidr) { Write-Warning '缺少 LAN_CIDR，无法设置防火墙规则的远程地址'; return $false }
            Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
            New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress $LanCidr -ErrorAction Stop | Out-Null
            Write-Host "防火墙：已放行入站 TCP $Port（仅来源 $LanCidr）"
            return $true
        } else {
            $rules = @(Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)
            if ($rules.Count -eq 0) {
                Write-Host '防火墙：未找到 ur-lan-proxy 规则，无需禁用'
                return $true
            }
            foreach ($r in $rules) {
                Disable-NetFirewallRule -Name $r.Name -ErrorAction Stop | Out-Null
            }
            Write-Host '防火墙：已禁用 ur-lan-proxy 规则'
            return $true
        }
    } catch {
        Write-Warning ('防火墙规则设置失败：' + $_.Exception.Message)
        if ($RuleAction -eq 'on') {
            Write-Host "可在管理员 PowerShell 中手动执行：New-NetFirewallRule -DisplayName '$ruleName' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress '$LanCidr'"
        } else {
            Write-Host "可在管理员 PowerShell 中手动执行：Disable-NetFirewallRule -DisplayName '$ruleName'"
        }
        return $false
    }
}

function Resolve-RemoteFromParams {
    param([string]$GivenHost, [int]$GivenPort)
    $h = $GivenHost.Trim()
    if ([string]::IsNullOrWhiteSpace($h)) { throw '代理服务器地址不能为空' }
    $p = $GivenPort
    if ($p -le 0) {
        $saved = Get-SavedConfig
        if ($saved -and $saved.Mode -eq 'remote') { $p = $saved.Port } else { $p = 7890 }
    }
    if ($p -lt 1 -or $p -gt 65535) { throw "端口无效：$p" }
    return (Save-Config -Mode 'remote' -HostName $h -Port $p)
}

function Resolve-InteractiveConfig {
    $defaultChoice = '2'
    if ((Get-InstallPort) -gt 0) { $defaultChoice = '1' }
    Write-Host '请选择代理模式：'
    Write-Host '  1 = 本机服务端（Windows 独立运行 sing-box，local）'
    Write-Host '  2 = 远程客户端（连接另一台运行 ur-lan-proxy 的服务器，remote）'
    $choice = ''
    while ($true) {
        $choice = Read-Host "输入 1 或 2 [默认 $defaultChoice]"
        if ([string]::IsNullOrWhiteSpace($choice)) { $choice = $defaultChoice }
        $choice = $choice.Trim()
        if ($choice -eq '1' -or $choice -eq '2') { break }
        Write-Host '请输入 1 或 2。'
    }
    if ($choice -eq '1') {
        $port = Get-InstallPort
        if ($port -le 0) {
            Write-Host "未检测到本机服务端安装（$base\install.conf 缺少 PORT）。请先运行 windows\install.ps1 安装。" -ForegroundColor Red
            return $null
        }
        return (Save-Config -Mode 'local' -HostName '127.0.0.1' -Port $port)
    }
    $h = ''
    while ([string]::IsNullOrWhiteSpace($h)) {
        $h = Read-Host '请输入远程服务器的局域网 IP（或主机名）'
        if ($null -ne $h) { $h = $h.Trim() }
    }
    $p = 0
    while ($p -lt 1) {
        $ans = Read-Host '请输入代理端口（直接回车 = 7890）'
        if ([string]::IsNullOrWhiteSpace($ans)) {
            $p = 7890
        } else {
            $tmp = 0
            if ([int]::TryParse($ans.Trim(), [ref]$tmp) -and $tmp -ge 1 -and $tmp -le 65535) {
                $p = $tmp
            } else {
                Write-Host '端口无效（1-65535），请重新输入。'
            }
        }
    }
    return (Save-Config -Mode 'remote' -HostName $h -Port $p)
}

function Get-SharedListen {
    $cfgPath = Join-Path $base 'config.json'
    if (-not (Test-Path -LiteralPath $cfgPath)) { return '' }
    try {
        $cfg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($ib in @($cfg.inbounds)) {
            if ($null -ne $ib -and ($ib.PSObject.Properties.Name -contains 'listen')) { return [string]$ib.listen }
        }
    } catch { }
    return ''
}

switch ($Action) {
    'on' {
        $cfg = $null
        if (-not [string]::IsNullOrWhiteSpace($ProxyHost)) {
            $cfg = Resolve-RemoteFromParams -GivenHost $ProxyHost -GivenPort $ProxyPort
        } else {
            $cfg = Get-SavedConfig
            if ($null -eq $cfg) {
                Write-Host '尚未配置代理模式，先完成设置：'
                $cfg = Resolve-InteractiveConfig
                if ($null -eq $cfg) { exit 1 }
            } elseif ($ProxyPort -gt 0 -and $cfg.Mode -eq 'remote') {
                if ($ProxyPort -gt 65535) { Write-Host "端口无效：$ProxyPort" -ForegroundColor Red; exit 1 }
                $cfg = Save-Config -Mode 'remote' -HostName $cfg.HostName -Port $ProxyPort
            }
        }
        if ($cfg.Mode -eq 'local') {
            $cfgPath = Join-Path $base 'config.json'
            if (-not (Test-Path -LiteralPath $cfgPath)) {
                Write-Host "错误：缺少 $cfgPath，请先完成 install.ps1 或运行 pin-exit.ps1 生成配置。" -ForegroundColor Red
                exit 1
            }
            $start = Start-LocalProxy -Port $cfg.Port
            if ($start.Exited) {
                Write-Host ("启动本机 sing-box 失败：" + $start.Error) -ForegroundColor Red
                exit 1
            }
            if (-not $start.Ok) {
                if (-not $start.Started -and -not $start.AlreadyRunning) {
                    Write-Host ("启动本机 sing-box 失败：" + $start.Error) -ForegroundColor Red
                    exit 1
                }
                Write-Warning $start.Error
            }
            $proxyServer = "127.0.0.1:$($cfg.Port)"
            $proxyUrl = "http://$proxyServer"
            Enable-SystemProxy -ProxyServer $proxyServer -ProxyUrl $proxyUrl
            if ($start.AlreadyRunning) {
                Write-Host "Windows 代理已开启（local 本机服务端）：$proxyUrl（sing-box 已在运行，PID $($start.Pid)）"
            } else {
                Write-Host "Windows 代理已开启（local 本机服务端）：$proxyUrl（sing-box PID $($start.Pid)）"
            }
            Write-Host '系统代理 + 用户环境变量已设置（当前 PowerShell 立即生效，已开的 cmd 需重开）。'
        } else {
            $proxyServer = "$($cfg.HostName):$($cfg.Port)"
            $proxyUrl = "http://$proxyServer"
            if (-not (Test-ProxyPort -TargetHost $cfg.HostName -TargetPort $cfg.Port)) {
                Write-Warning "无法连接 ${proxyServer}：请确认服务器在同一局域网且代理服务正在运行。"
            }
            Enable-SystemProxy -ProxyServer $proxyServer -ProxyUrl $proxyUrl
            Write-Host "Windows 代理已开启（remote 远程客户端）：$proxyUrl（系统代理 + 用户环境变量；当前 PowerShell 立即生效，已开的 cmd 需重开）"
        }
    }
    'off' {
        $cfg = Get-SavedConfig
        Disable-SystemProxy
        if ($cfg -and $cfg.Mode -eq 'local') {
            $stopped = Stop-LocalProxy
            if ($stopped) {
                Write-Host '本机 sing-box 已停止（如未运行则已清理 PID 文件）'
            } else {
                Write-Warning '停止本机 sing-box 失败，请手动结束 sing-box 进程。'
            }
        }
        Write-Host 'Windows 代理已关闭'
    }
    'status' {
        $r = Get-ProxyRegistry
        if ($r.Enabled -eq 1) { $state = '开启' } else { $state = '关闭' }
        if ($r.Server) { $srv = '  ' + $r.Server } else { $srv = '' }
        Write-Host "系统代理（WinINet）：$state$srv"
        $envProxy = $env:HTTPS_PROXY
        if (-not $envProxy) { $envProxy = $env:HTTP_PROXY }
        if (-not $envProxy) { $envProxy = '未开启' }
        Write-Host "当前会话环境变量代理：$envProxy"
        $saved = Get-SavedConfig
        if ($saved) {
            if ($saved.Mode -eq 'local') {
                Write-Host '模式：local（本机服务端）'
                $procId = Get-LocalProxyPid
                if ($procId -gt 0) {
                    Write-Host "本机 sing-box：运行中（PID $procId）"
                } else {
                    Write-Host '本机 sing-box：未运行'
                }
                if (Test-ProxyPort -TargetHost '127.0.0.1' -TargetPort $saved.Port) { $pState = '可达' } else { $pState = '不可达' }
                Write-Host "本机代理端口 127.0.0.1:$($saved.Port)：$pState"
                $listen = Get-SharedListen
                if ($listen -eq '0.0.0.0') {
                    Write-Host '局域网共享：开启（inbound listen=0.0.0.0）'
                } elseif ($listen -eq '127.0.0.1') {
                    Write-Host '局域网共享：关闭（inbound listen=127.0.0.1）'
                } elseif ($listen) {
                    Write-Host "局域网共享：inbound listen=$listen"
                } else {
                    Write-Host '局域网共享：未知（缺少 config.json）'
                }
            } else {
                Write-Host '模式：remote（远程客户端）'
                if (Test-ProxyPort -TargetHost $saved.HostName -TargetPort $saved.Port) { $reachable = '可达' } else { $reachable = '不可达' }
                Write-Host "已保存的远程代理服务器 $($saved.HostName):$($saved.Port)：$reachable"
            }
        } else {
            Write-Host '模式：未配置'
            Write-Host '尚未配置代理（运行 urproxy set 选择模式，或运行 urproxy on 按提示设置）'
        }
    }
    'set' {
        if (-not [string]::IsNullOrWhiteSpace($ProxyHost)) {
            $cfg = Resolve-RemoteFromParams -GivenHost $ProxyHost -GivenPort $ProxyPort
        } else {
            $cfg = Resolve-InteractiveConfig
            if ($null -eq $cfg) { exit 1 }
        }
        Write-Host "已保存代理配置：mode=$($cfg.Mode) host=$($cfg.HostName) port=$($cfg.Port)（$configPath）"
    }
    'share' {
        if ($ShareAction -ne 'on' -and $ShareAction -ne 'off') {
            Write-Host '用法: urproxy share on | share off' -ForegroundColor Red
            exit 1
        }
        $cfg = Get-SavedConfig
        if ($null -eq $cfg) {
            Write-Host '尚未配置代理模式（运行 urproxy set 并选择 1 = 本机服务端）。' -ForegroundColor Red
            exit 1
        }
        if ($cfg.Mode -ne 'local') {
            Write-Host 'urproxy share 仅用于本机服务端（local）模式；当前为 remote 远程客户端。' -ForegroundColor Red
            exit 1
        }
        $cfgPath = Join-Path $base 'config.json'
        if (-not (Test-Path -LiteralPath $cfgPath)) {
            Write-Host "错误：缺少 $cfgPath，请先完成安装并钉住出口。" -ForegroundColor Red
            exit 1
        }
        if ($ShareAction -eq 'on') { $listenTarget = '0.0.0.0' } else { $listenTarget = '127.0.0.1' }
        try {
            $jsonCfg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $inbounds = @($jsonCfg.inbounds)
            if ($inbounds.Count -eq 0) { throw 'config.json 中没有 inbounds' }
            foreach ($ib in $inbounds) {
                if ($null -eq $ib) { continue }
                if ($ib.PSObject.Properties.Name -contains 'listen') {
                    $ib.listen = $listenTarget
                } else {
                    $ib | Add-Member -NotePropertyName listen -NotePropertyValue $listenTarget -Force
                }
            }
            $jsonCfg.inbounds = $inbounds
            $outJson = ConvertTo-Json -InputObject $jsonCfg -Depth 10
            Write-TextNoBom -Path $cfgPath -Text ($outJson + "`n")
        } catch {
            Write-Host ("修改 config.json 失败：" + $_.Exception.Message) -ForegroundColor Red
            exit 1
        }
        $lanCidr = Get-ConfValue -Name 'LAN_CIDR' -Default ''
        if ($ShareAction -eq 'on') {
            [void](Set-FirewallRule -RuleAction 'on' -Port $cfg.Port -LanCidr $lanCidr)
            Write-Host '已在 config.json 中设置 inbound listen=0.0.0.0（局域网共享开启）'
        } else {
            [void](Set-FirewallRule -RuleAction 'off' -Port $cfg.Port -LanCidr $lanCidr)
            Write-Host '已在 config.json 中设置 inbound listen=127.0.0.1（局域网共享关闭）'
        }
        $procId = Get-LocalProxyPid
        if ($procId -gt 0) {
            Write-Host "本机 sing-box 正在运行（PID $procId），重启使新监听地址生效..."
            $restart = Restart-LocalProxy -Port $cfg.Port
            if ($restart.Ok) {
                Write-Host "已重启 sing-box（PID $($restart.Pid)）"
            } else {
                Write-Host ("重启 sing-box 失败：" + $restart.Error) -ForegroundColor Red
                exit 1
            }
        } else {
            Write-Host '本机 sing-box 未运行，新监听地址将在下次 urproxy on 时生效。'
        }
    }
}
