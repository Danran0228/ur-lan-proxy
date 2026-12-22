# common.ps1 — ur-lan-proxy Windows 版公共函数（PowerShell 5.1）
# 由 windows/install.ps1 复制到 %APPDATA%\ur-lan-proxy\，供各 .ps1 脚本 dot-source。

function Initialize-UrTls {
    try {
        $cur = [System.Net.ServicePointManager]::SecurityProtocol
        [System.Net.ServicePointManager]::SecurityProtocol = $cur -bor [System.Net.SecurityProtocolType]::Tls12
    } catch { }
}

function Get-UrBaseDir {
    if ($env:UR_LAN_PROXY_DIR) { return $env:UR_LAN_PROXY_DIR }
    if ($env:APPDATA) { return (Join-Path $env:APPDATA 'ur-lan-proxy') }
    return (Join-Path ([System.IO.Path]::GetTempPath()) 'ur-lan-proxy')
}

function Write-UrText {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Text = ''
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Write-UrJson {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        $Object
    )
    $json = ConvertTo-Json -InputObject $Object -Depth 10
    Write-UrText -Path $Path -Text ($json + "`n")
}

function ConvertTo-UrHashtable {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [System.Collections.IDictionary]) {
        $map = @{}
        foreach ($k in @($Value.Keys)) {
            $map[[string]$k] = ConvertTo-UrHashtable -Value $Value[$k]
        }
        return $map
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $Value) {
            [void]$list.Add((ConvertTo-UrHashtable -Value $item))
        }
        return ,$list.ToArray()
    }
    if ($Value -is [pscustomobject]) {
        $map = @{}
        foreach ($p in $Value.PSObject.Properties) {
            $map[$p.Name] = ConvertTo-UrHashtable -Value $p.Value
        }
        return $map
    }
    return $Value
}

function Get-UrValue {
    param($Object, [string]$Key)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Key)) { return $Object[$Key] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Key]
    if ($null -ne $prop) { return $prop.Value }
    return $null
}

function Get-UrConfValue {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$Default = '',
        [string]$BaseDir = ''
    )
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    $conf = Join-Path $BaseDir 'install.conf'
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

function Get-UrApiKey {
    param([string]$BaseDir = '')
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    $p = Join-Path $BaseDir 'api-key.txt'
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少 API key: $p" }
    $k = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8).Trim()
    if (-not $k) { throw "API key 为空: $p" }
    return $k
}

function Resolve-UrSingBoxPath {
    param([string]$InputPath)
    if ([string]::IsNullOrWhiteSpace($InputPath)) { return $null }
    $p = $InputPath.Trim().Trim('"')
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        return (Resolve-Path -LiteralPath $p).Path
    }
    $cmd = Get-Command $p -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    if (-not $p.EndsWith('.exe')) {
        $cmd = Get-Command ($p + '.exe') -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { return $cmd.Source }
    }
    return $null
}

function Find-UrSingBox {
    param([string]$BaseDir = '')
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    if ($env:SING_BOX) { return $env:SING_BOX }
    $conf = Get-UrConfValue -Name 'SING_BOX' -Default '' -BaseDir $BaseDir
    if ($conf) { return $conf }
    $cmd = Get-Command 'sing-box' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) {
        $cmd = Get-Command 'sing-box.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if ($cmd) { return $cmd.Source }
    return 'sing-box'
}

function Get-UrCurlPath {
    $cmd = Get-Command 'curl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return 'curl.exe'
}

function ConvertTo-UrArgString {
    param([string[]]$Arguments)
    $parts = New-Object System.Collections.ArrayList
    foreach ($a in $Arguments) {
        $s = ''
        if ($null -ne $a) { $s = [string]$a }
        if ($s.Length -eq 0) { [void]$parts.Add('""'); continue }
        if ($s -notmatch '[\s"]') { [void]$parts.Add($s); continue }
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append('"')
        $backslashes = 0
        for ($i = 0; $i -lt $s.Length; $i++) {
            $ch = [int]$s[$i]
            if ($ch -eq 92) { $backslashes++; continue }
            if ($ch -eq 34) {
                if ($backslashes -gt 0) { [void]$sb.Append(('\' * ($backslashes * 2))) }
                $backslashes = 0
                [void]$sb.Append('\"')
            } else {
                if ($backslashes -gt 0) {
                    [void]$sb.Append(('\' * $backslashes))
                    $backslashes = 0
                }
                [void]$sb.Append($s[$i])
            }
        }
        if ($backslashes -gt 0) { [void]$sb.Append(('\' * ($backslashes * 2))) }
        [void]$sb.Append('"')
        [void]$parts.Add($sb.ToString())
    }
    return ($parts.ToArray() -join ' ')
}

function Invoke-ProcessCapture {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [int]$TimeoutSeconds = 60
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = ConvertTo-UrArgString -Arguments $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    try {
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    } catch { }
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
    } catch {
        return [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = $_.Exception.Message; TimedOut = $false; Started = $false }
    }
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    $exited = $proc.WaitForExit($TimeoutSeconds * 1000)
    $timedOut = $false
    if (-not $exited) {
        $timedOut = $true
        try { $proc.Kill() } catch { }
        try { [void]$proc.WaitForExit(3000) } catch { }
    }
    $out = ''
    $err = ''
    try { $out = $outTask.Result } catch { }
    try { $err = $errTask.Result } catch { }
    $code = -1
    try { $code = $proc.ExitCode } catch { }
    try { $proc.Dispose() } catch { }
    return [pscustomobject]@{ ExitCode = $code; StdOut = $out; StdErr = $err; TimedOut = $timedOut; Started = $true }
}

function Get-UrSingBoxVersion {
    param([string]$SingBox)
    if (-not $SingBox) { return '' }
    $r = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('version') -TimeoutSeconds 10
    $text = ([string]$r.StdOut) + "`n" + ([string]$r.StdErr)
    if ($text -match 'sing-box version\s+([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)') { return $Matches[1] }
    if ($text -match '([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)') { return $Matches[1] }
    return ''
}

function Invoke-UrApi {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        $Body = $null,
        [string]$Method = 'POST',
        [int]$TimeoutSec = 30,
        [string]$BaseDir = ''
    )
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    try {
        $key = Get-UrApiKey -BaseDir $BaseDir
    } catch {
        return @{ _error = $_.Exception.Message }
    }
    $uri = 'https://api.bringyour.com' + $Path
    $headers = @{ Authorization = 'Bearer ' + $key; Accept = 'application/json' }
    $params = @{ Uri = $uri; Method = $Method; Headers = $headers; TimeoutSec = $TimeoutSec }
    if ($null -ne $Body) {
        $json = ConvertTo-Json -InputObject $Body -Depth 10 -Compress
        $params['ContentType'] = 'application/json'
        $params['Body'] = [System.Text.Encoding]::UTF8.GetBytes($json)
    }
    try {
        $resp = Invoke-RestMethod @params
        return (ConvertTo-UrHashtable -Value $resp)
    } catch {
        $status = 0
        $text = ''
        $errMsg = $_.Exception.Message
        try {
            $errResp = $_.Exception.Response
            if ($null -ne $errResp) {
                try { $status = [int]$errResp.StatusCode } catch { }
                try {
                    $stream = $errResp.GetResponseStream()
                    if ($null -ne $stream) {
                        $reader = New-Object System.IO.StreamReader($stream)
                        $text = $reader.ReadToEnd()
                        $reader.Close()
                    }
                } catch {
                    try {
                        if ($null -ne $errResp.Content) {
                            $text = $errResp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                        }
                    } catch { }
                }
            }
        } catch { }
        $result = @{ _http = $status }
        if ($text) {
            try {
                $parsed = $text | ConvertFrom-Json
                $ht = ConvertTo-UrHashtable -Value $parsed
                if ($ht -is [System.Collections.IDictionary]) {
                    foreach ($k in @($ht.Keys)) { $result[$k] = $ht[$k] }
                }
            } catch {
                $t = [string]$text
                if ($t.Length -gt 300) { $t = $t.Substring(0, 300) }
                $result['_body'] = $t
            }
        }
        if ($status -eq 0 -and $errMsg) {
            if ($errMsg.Length -gt 200) { $errMsg = $errMsg.Substring(0, 200) }
            $result['_error'] = $errMsg
        }
        return $result
    }
}

function Get-UrFailureMessage {
    param($Result)
    if ($null -eq $Result) { return 'no response' }
    foreach ($k in @('error', '_error', '_http', '_body')) {
        if ($Result -is [System.Collections.IDictionary]) {
            if ($Result.Contains($k) -and $Result[$k]) { return [string]$Result[$k] }
        } else {
            $v = Get-UrValue -Object $Result -Key $k
            if ($v) { return [string]$v }
        }
    }
    return 'unknown error'
}

function Test-UrTcpPort {
    param(
        [Parameter(Mandatory = $true)][string]$TargetHost,
        [Parameter(Mandatory = $true)][int]$TargetPort,
        [int]$TimeoutMs = 2000
    )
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

function Wait-UrTcpPort {
    param(
        [Parameter(Mandatory = $true)][string]$TargetHost,
        [Parameter(Mandatory = $true)][int]$TargetPort,
        [int]$TimeoutSeconds = 10
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        if (Test-UrTcpPort -TargetHost $TargetHost -TargetPort $TargetPort -TimeoutMs 800) { return $true }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Test-UrSingBoxProcess {
    param([int]$ProcessId, [string]$BaseDir = '')
    if ($ProcessId -le 0) { return $false }
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $proc) { return $false }
    if ($proc.ProcessName -like 'sing-box*') { return $true }
    try {
        $leaf = ''
        if ($proc.Path) { $leaf = Split-Path -Leaf $proc.Path }
        if ($leaf -like 'sing-box*.exe') { return $true }
        if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
        $sb = Resolve-UrSingBoxPath -InputPath (Find-UrSingBox -BaseDir $BaseDir)
        if ($sb -and $proc.Path -and ([System.IO.Path]::GetFullPath($proc.Path) -ieq [System.IO.Path]::GetFullPath($sb))) { return $true }
    } catch { }
    return $false
}

function Get-UrLocalProxyPid {
    param([string]$BaseDir = '')
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    $pidFile = Join-Path $BaseDir 'sing-box.pid'
    if (-not (Test-Path -LiteralPath $pidFile)) { return 0 }
    try {
        $raw = [System.IO.File]::ReadAllText($pidFile, [System.Text.Encoding]::UTF8).Trim()
        $procId = 0
        if (-not [int]::TryParse($raw, [ref]$procId)) { return 0 }
        if ($procId -le 0) { return 0 }
        if (-not (Test-UrSingBoxProcess -ProcessId $procId -BaseDir $BaseDir)) { return 0 }
        return $procId
    } catch {
        return 0
    }
}

function Stop-UrLocalSingBox {
    param([string]$BaseDir = '')
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    $pidFile = Join-Path $BaseDir 'sing-box.pid'
    $procId = Get-UrLocalProxyPid -BaseDir $BaseDir
    $ok = $true
    if ($procId -gt 0) {
        try {
            Stop-Process -Id $procId -Force -ErrorAction Stop
        } catch {
            $ok = $false
        }
        if ($ok) {
            for ($i = 0; $i -lt 30; $i++) {
                if (-not (Test-UrSingBoxProcess -ProcessId $procId -BaseDir $BaseDir)) { break }
                Start-Sleep -Milliseconds 100
            }
            if (Test-UrSingBoxProcess -ProcessId $procId -BaseDir $BaseDir) { $ok = $false }
        }
    }
    if ($ok -and (Test-Path -LiteralPath $pidFile)) {
        try { Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue } catch { }
    }
    return $ok
}

function Start-UrLocalSingBox {
    param(
        [string]$BaseDir = '',
        [string]$SingBox = '',
        [int]$Port = 0
    )
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    if ($Port -le 0) {
        $confPort = 0
        $confVal = Get-UrConfValue -Name 'PORT' -Default '' -BaseDir $BaseDir
        if ([int]::TryParse($confVal, [ref]$confPort) -and $confPort -gt 0) { $Port = $confPort } else { $Port = 7890 }
    }
    if (-not $SingBox) { $SingBox = Find-UrSingBox -BaseDir $BaseDir }
    $running = Get-UrLocalProxyPid -BaseDir $BaseDir
    if ($running -gt 0) {
        $ready = Wait-UrTcpPort -TargetHost '127.0.0.1' -TargetPort $Port -TimeoutSeconds 3
        $runErr = ''
        if (-not $ready) { $runErr = "本机 sing-box 已在运行（PID $running）但端口 127.0.0.1:$Port 不可达" }
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $true; Ok = $ready; Pid = $running; Exited = $false; Error = $runErr }
    }
    $cfg = Join-Path $BaseDir 'config.json'
    if (-not (Test-Path -LiteralPath $cfg)) {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = "缺少配置文件 $cfg" }
    }
    $resolved = Resolve-UrSingBoxPath -InputPath $SingBox
    if (-not $resolved) {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = "找不到可执行的 sing-box: $SingBox" }
    }
    $logFile = Join-Path $BaseDir 'sing-box.log'
    $outFile = Join-Path $BaseDir 'sing-box.stdout.log'
    $pidFile = Join-Path $BaseDir 'sing-box.pid'
    $argLine = 'run -c "' + $cfg + '"'
    try {
        $proc = Start-Process -FilePath $resolved -ArgumentList $argLine -WorkingDirectory $BaseDir -WindowStyle Hidden -RedirectStandardOutput $outFile -RedirectStandardError $logFile -PassThru
    } catch {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = ("启动 sing-box 失败：" + $_.Exception.Message) }
    }
    if ($null -eq $proc -or $proc.Id -le 0) {
        return [pscustomobject]@{ Started = $false; AlreadyRunning = $false; Ok = $false; Pid = 0; Exited = $false; Error = '启动 sing-box 失败：未返回进程 ID' }
    }
    Write-UrText -Path $pidFile -Text ([string]$proc.Id + "`n")
    $deadline = (Get-Date).AddSeconds(10)
    $exited = $false
    $ready = $false
    do {
        if (Test-UrTcpPort -TargetHost '127.0.0.1' -TargetPort $Port -TimeoutMs 800) { $ready = $true; break }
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

function Restart-UrLocalSingBox {
    param(
        [string]$BaseDir = '',
        [string]$SingBox = '',
        [int]$Port = 0
    )
    if (-not $BaseDir) { $BaseDir = Get-UrBaseDir }
    $existing = Get-UrLocalProxyPid -BaseDir $BaseDir
    if ($existing -le 0) {
        return [pscustomobject]@{ WasRunning = $false; Ok = $true; Started = $false; Pid = 0; Error = '' }
    }
    if (-not $SingBox) { $SingBox = Find-UrSingBox -BaseDir $BaseDir }
    if ($Port -le 0) {
        $confPort = 0
        $confVal = Get-UrConfValue -Name 'PORT' -Default '' -BaseDir $BaseDir
        if ([int]::TryParse($confVal, [ref]$confPort) -and $confPort -gt 0) { $Port = $confPort } else { $Port = 7890 }
    }
    if (-not (Stop-UrLocalSingBox -BaseDir $BaseDir)) {
        return [pscustomobject]@{ WasRunning = $true; Ok = $false; Started = $false; Pid = 0; Error = '无法停止旧的 sing-box 进程' }
    }
    Start-Sleep -Milliseconds 200
    $start = Start-UrLocalSingBox -BaseDir $BaseDir -SingBox $SingBox -Port $Port
    return [pscustomobject]@{ WasRunning = $true; Ok = $start.Ok; Started = $start.Started; Pid = $start.Pid; Error = $start.Error }
}

function Test-UrIsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Set-UrFirewallRule {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('on', 'off')][string]$Action,
        [int]$Port = 0,
        [string]$LanCidr = ''
    )
    $ruleName = 'ur-lan-proxy'
    if (-not (Test-UrIsAdmin)) {
        if ($Action -eq 'on') {
            Write-Host '防火墙：当前不是管理员，未自动添加规则。请以管理员身份打开 PowerShell 执行：'
            Write-Host "  Remove-NetFirewallRule -DisplayName '$ruleName' -ErrorAction SilentlyContinue; New-NetFirewallRule -DisplayName '$ruleName' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress '$LanCidr'"
        } else {
            Write-Host '防火墙：当前不是管理员，未禁用规则。如需禁用，请以管理员身份打开 PowerShell 执行：'
            Write-Host "  Disable-NetFirewallRule -DisplayName '$ruleName' -ErrorAction SilentlyContinue"
        }
        return $false
    }
    try {
        if ($Action -eq 'on') {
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
        if ($Action -eq 'on') {
            Write-Host "可在管理员 PowerShell 中手动执行：New-NetFirewallRule -DisplayName '$ruleName' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress '$LanCidr'"
        } else {
            Write-Host "可在管理员 PowerShell 中手动执行：Disable-NetFirewallRule -DisplayName '$ruleName'"
        }
        return $false
    }
}
