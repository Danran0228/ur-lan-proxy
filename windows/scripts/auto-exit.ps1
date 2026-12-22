# auto-exit.ps1 — URnetwork 固定出口健康检查 / 自动切换（移植 scripts/auto-exit.py）
# 默认 dry-run：只探测、只判断、只写日志；加 -Apply 才会真的删当前代理 → 钉住下一个候选 → 改配置 → 重启本机 sing-box。
# 判定逻辑与阈值同 Linux 版：快速判死（直连 502/503 连续 3 轮）、慢死（最近 3 轮成功率 <30% 且至少 4 次）、
# 冷却 30 分钟、每小时最多 3 次、候选失败冷却 1 小时。
# 本地服务判断：按 sing-box.pid 对应进程是否存活；不活跃时写 service_down... 并保存状态退出。
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Once
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-UrTls

$BaseDir = Get-UrBaseDir
$StateFile = Join-Path $BaseDir 'auto-exit-state.json'
$LogFile = Join-Path $BaseDir 'auto-exit.log'
$ResultsFile = Join-Path $BaseDir 'select-results.json'
$SelectedFile = Join-Path $BaseDir 'selected-exit.json'
$UrlFile = Join-Path $BaseDir 'url.txt'
$ProbeUrl = 'https://cp.cloudflare.com/generate_204'
$ProbeTimeout = 25
$ProbesPerRound = 2
$WindowRounds = 3
$LowSuccessRate = 0.30
$MinRequestsForRate = 4
$DeadConsecutive = 3
$CooldownS = 1800
$MaxSwitchesPerHour = 3
$MaxAttemptsPerSwitch = 3
$FailedCandidateCooldownS = 3600

$Port = 7890
$portVal = Get-UrConfValue -Name 'PORT' -Default '' -BaseDir $BaseDir
$tmpPort = 0
if ([int]::TryParse($portVal, [ref]$tmpPort) -and $tmpPort -gt 0) { $Port = $tmpPort }
$ServiceProxy = "http://127.0.0.1:$Port"
$SingBox = Find-UrSingBox -BaseDir $BaseDir
$resolvedSb = Resolve-UrSingBoxPath -InputPath $SingBox
if ($resolvedSb) { $SingBox = $resolvedSb }
$CurlExe = Get-UrCurlPath

function Get-NowEpoch {
    return [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}

function Write-ExitLog {
    param([string]$Message)
    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $Message
    Write-Host $line
    try {
        $dir = Split-Path -Parent $LogFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $enc = New-Object System.Text.UTF8Encoding -ArgumentList $false
        [System.IO.File]::AppendAllText($LogFile, $line + "`n", $enc)
    } catch { }
}

function Get-EmptyState {
    return @{ rounds = @(); switches = @(); last_switch_ts = 0; failed = @{} }
}

function Import-ExitState {
    if (Test-Path -LiteralPath $StateFile) {
        try {
            $parsed = ConvertTo-UrHashtable -Value ([System.IO.File]::ReadAllText($StateFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
            if ($parsed -is [System.Collections.IDictionary]) {
                if (-not $parsed.Contains('rounds') -or $null -eq $parsed['rounds']) { $parsed['rounds'] = @() }
                if (-not $parsed.Contains('switches') -or $null -eq $parsed['switches']) { $parsed['switches'] = @() }
                if (-not $parsed.Contains('last_switch_ts') -or $null -eq $parsed['last_switch_ts']) { $parsed['last_switch_ts'] = 0 }
                if (-not $parsed.Contains('failed') -or $null -eq $parsed['failed'] -or -not ($parsed['failed'] -is [System.Collections.IDictionary])) { $parsed['failed'] = @{} }
                return $parsed
            }
        } catch { }
    }
    return (Get-EmptyState)
}

function Save-ExitState {
    param($State)
    $rounds = @()
    if ($State.Contains('rounds') -and $null -ne $State['rounds']) {
        $rounds = @($State['rounds'])
        if ($rounds.Count -gt 10) {
            $rounds = @($rounds[($rounds.Count - 10)..($rounds.Count - 1)])
        }
    }
    $State['rounds'] = $rounds
    $switches = @()
    if ($State.Contains('switches') -and $null -ne $State['switches']) {
        $switches = @($State['switches'])
        if ($switches.Count -gt 20) {
            $switches = @($switches[($switches.Count - 20)..($switches.Count - 1)])
        }
    }
    $State['switches'] = $switches
    Write-UrJson -Path $StateFile -Object $State
}

function Get-ProxyUrl {
    if (-not (Test-Path -LiteralPath $UrlFile)) { throw "缺少 $UrlFile" }
    $u = [System.IO.File]::ReadAllText($UrlFile, [System.Text.Encoding]::UTF8).Trim()
    if (-not $u) { throw "$UrlFile 为空" }
    return $u
}

function Get-SanitizedText {
    param([string]$Text, [string]$Url)
    if ($null -eq $Text) { $Text = '' }
    try {
        $uri = $null
        try { $uri = New-Object System.Uri($Url) } catch { }
        if ($null -ne $uri -and $uri.Host) {
            $hostName = $uri.Host
            $Text = $Text.Replace($hostName, '<proxy>')
            $firstPart = $hostName.Split('.')[0]
            if ($firstPart) { $Text = $Text.Replace($firstPart, '<token>') }
        }
    } catch { }
    if ($Text.Length -gt 160) { $Text = $Text.Substring(0, 160) }
    return $Text
}

function Format-PyList {
    param($Value)
    if ($null -eq $Value) { return 'None' }
    $items = @()
    foreach ($v in @($Value)) {
        if ($null -eq $v) { $items += 'None' } else { $items += [string]$v }
    }
    return '[' + ($items -join ', ') + ']'
}

function Invoke-ExitProbe {
    param([Parameter(Mandatory = $true)][string]$ProxyUrl)
    $curlArgs = @('-4', '-sS', '-m', [string]$ProbeTimeout, '-x', $ProxyUrl, '-o', 'NUL',
        '-w', '%{http_code} %{time_total}', $ProbeUrl)
    $r = Invoke-ProcessCapture -FilePath $CurlExe -Arguments $curlArgs -TimeoutSeconds ($ProbeTimeout + 5)
    $code = 0
    $sec = $null
    $rc = $r.ExitCode
    $err = ([string]$r.StdErr).Trim()
    if ($r.TimedOut) {
        $code = 0
        $sec = $null
        $rc = 28
        $err = 'subprocess timeout'
    } else {
        $out = ([string]$r.StdOut).Trim()
        $parts = @()
        if ($out) { $parts = @($out -split '\s+') }
        if ($parts.Count -gt 0 -and $parts[0] -match '^\d+$') { $code = [int]$parts[0] }
        if ($parts.Count -gt 1) {
            $tmpSec = 0.0
            if ([double]::TryParse($parts[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$tmpSec)) {
                $sec = $tmpSec
            }
        }
    }
    if ($rc -eq 0 -and $code -eq 204) {
        $kind = 'ok'
    } elseif ($code -eq 502 -or $code -eq 503 -or ($err -match '\b50[23]\b')) {
        $kind = 'dead'
    } elseif ($rc -eq 28 -or $err.ToLowerInvariant().Contains('timed out')) {
        $kind = 'timeout'
    } elseif ($rc -eq 35 -or $rc -eq 56 -or ($err -imatch 'reset|EOF|SSL|TLS')) {
        $kind = 'reset'
    } else {
        $kind = 'other'
    }
    if ($null -ne $sec) { $secVal = [Math]::Round([double]$sec, 2) } else { $secVal = $null }
    return [ordered]@{
        ts = Get-NowEpoch
        kind = $kind
        code = $code
        rc = $rc
        sec = $secVal
        err = (Get-SanitizedText -Text $err -Url $ProxyUrl)
    }
}

function Get-RecordMinLat {
    param($Record)
    $vals = @()
    foreach ($x in @(Get-UrValue -Object $Record -Key 'lat_ms')) {
        if ($null -ne $x) { $vals += [double]$x }
    }
    if ($vals.Count -eq 0) { return 99999.0 }
    return [double](($vals | Measure-Object -Minimum).Minimum)
}

function Get-RecordDlScore {
    param($Record)
    $dl = Get-UrValue -Object $Record -Key 'dl_mbps'
    if ($null -eq $dl) { return 0.0 }
    return -[double]$dl
}

function Get-CandidateQueue {
    param([string]$CurrentProvider = '')
    $resList = @()
    if (-not (Test-Path -LiteralPath $ResultsFile)) { return $resList }
    try {
        $parsed = ConvertTo-UrHashtable -Value ([System.IO.File]::ReadAllText($ResultsFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        if ($null -ne $parsed) {
            if ($parsed -is [System.Collections.IDictionary]) {
                $resList = @($parsed)
            } elseif ($parsed -is [System.Collections.IEnumerable] -and -not ($parsed -is [string])) {
                $resList = @($parsed)
            }
        }
    } catch {
        return @()
    }
    $alive = @($resList | Where-Object { $null -ne $_ -and (Get-UrValue -Object $_ -Key 'exit_ip') })
    $aliveSorted = @($alive | Sort-Object @{ Expression = { Get-RecordMinLat -Record $_ } }, @{ Expression = { Get-RecordDlScore -Record $_ } })
    $out = @()
    foreach ($r in $aliveSorted) {
        $rawCid = Get-UrValue -Object $r -Key 'client_id'
        if ($rawCid -eq $CurrentProvider) { continue }
        $lats = @()
        foreach ($x in @(Get-UrValue -Object $r -Key 'lat_ms')) {
            if ($null -ne $x) { $lats += [double]$x }
        }
        $minLat = $null
        if ($lats.Count -gt 0) { $minLat = ($lats | Measure-Object -Minimum).Minimum }
        $out += [ordered]@{
            country = Get-UrValue -Object $r -Key 'country'
            provider_client_id = $rawCid
            city = Get-UrValue -Object $r -Key 'city'
            asn = Get-UrValue -Object $r -Key 'asn_org'
            min_lat_ms = $minLat
            dl_mbps = Get-UrValue -Object $r -Key 'dl_mbps'
        }
    }
    return $out
}

function Get-ExitEvaluation {
    param($State)
    $rounds = @()
    if ($State.Contains('rounds') -and $null -ne $State['rounds']) { $rounds = @($State['rounds']) }
    $windowRounds = @($rounds | Select-Object -Last $WindowRounds)
    $probes = @()
    foreach ($r in $windowRounds) {
        if ($null -eq $r) { continue }
        $rp = Get-UrValue -Object $r -Key 'probes'
        if ($null -ne $rp) { $probes += @($rp) }
    }
    $consecDead = 0
    for ($i = $rounds.Count - 1; $i -ge 0; $i--) {
        $rd = $rounds[$i]
        if ($null -ne $rd -and (Get-UrValue -Object $rd -Key 'direct_dead')) {
            $consecDead++
        } else {
            break
        }
    }
    $reason = $null
    if ($consecDead -ge $DeadConsecutive) {
        $reason = "dead_signal x$consecDead"
    } else {
        $okCount = 0
        foreach ($p in $probes) {
            if ($null -ne $p -and (Get-UrValue -Object $p -Key 'kind') -eq 'ok') { $okCount++ }
        }
        if ($probes.Count -ge $MinRequestsForRate -and ($okCount / [double]$probes.Count) -lt $LowSuccessRate) {
            $reason = "low_success $okCount/$($probes.Count) over last $($windowRounds.Count) rounds"
        }
    }
    $cooled = $false
    if ($reason) {
        $t = Get-NowEpoch
        $last = 0
        if ($State.Contains('last_switch_ts') -and $null -ne $State['last_switch_ts']) { $last = [int64]$State['last_switch_ts'] }
        if (($t - $last) -lt $CooldownS) { $cooled = $true }
        $switches = @()
        if ($State.Contains('switches') -and $null -ne $State['switches']) { $switches = @($State['switches']) }
        $recent = 0
        foreach ($s in $switches) {
            if ($null -ne $s -and (($t - [int64]$s) -lt 3600)) { $recent++ }
        }
        if ($recent -ge $MaxSwitchesPerHour) { $cooled = $true }
    }
    return [pscustomobject]@{ Reason = $reason; Cooled = $cooled }
}

function Invoke-ProbeOnce {
    param([string]$ProxyUrl)
    $p = $null
    for ($i = 0; $i -lt 2; $i++) {
        $p = Invoke-ExitProbe -ProxyUrl $ProxyUrl
        if ($p['kind'] -eq 'ok') { return $p }
    }
    return $p
}

function Convert-ProxyUrlToHostPort {
    param([string]$Url)
    if (-not $Url) { return $null }
    try {
        $uri = New-Object System.Uri($Url)
    } catch {
        return $null
    }
    $authority = $Url
    $idx = $Url.IndexOf('://')
    if ($idx -ge 0) { $authority = $Url.Substring($idx + 3) }
    $cut = $authority.IndexOfAny([char[]]@('/', '?', '#'))
    if ($cut -ge 0) { $authority = $authority.Substring(0, $cut) }
    if ($authority -notmatch ':(\d+)$') { return $null }
    $port = [int]$Matches[1]
    if (-not $uri.Host -or $port -le 0) { return $null }
    return [pscustomobject]@{ Host = $uri.Host; Port = $port }
}

function Update-ConfigOutbound {
    param([string]$ServerHost, [int]$ServerPort)
    $cfgPath = Join-Path $BaseDir 'config.json'
    if (-not (Test-Path -LiteralPath $cfgPath)) { throw "缺少 $cfgPath" }
    $cfg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $out = $null
    foreach ($o in @($cfg.outbounds)) {
        if ($null -ne $o -and ($o.PSObject.Properties.Name -contains 'tag') -and [string]$o.tag -eq 'ur-out') {
            $out = $o
            break
        }
    }
    if ($null -eq $out) { throw 'config.json 缺少 ur-out outbound' }
    if ($out.PSObject.Properties.Name -contains 'server') { $out.server = $ServerHost } else { $out | Add-Member -NotePropertyName server -NotePropertyValue $ServerHost -Force }
    if ($out.PSObject.Properties.Name -contains 'server_port') { $out.server_port = $ServerPort } else { $out | Add-Member -NotePropertyName server_port -NotePropertyValue $ServerPort -Force }
    if (-not ($out.PSObject.Properties.Name -contains 'tls') -or $null -eq $out.tls) {
        $out | Add-Member -NotePropertyName tls -NotePropertyValue ([pscustomobject]@{ enabled = $true; server_name = $ServerHost }) -Force
    } else {
        if ($out.tls.PSObject.Properties.Name -contains 'server_name') {
            $out.tls.server_name = $ServerHost
        } else {
            $out.tls | Add-Member -NotePropertyName server_name -NotePropertyValue $ServerHost -Force
        }
    }
    $json = ConvertTo-Json -InputObject $cfg -Depth 10
    Write-UrText -Path $cfgPath -Text ($json + "`n")
}

function Get-SelectedRecord {
    if (-not (Test-Path -LiteralPath $SelectedFile)) { return @{} }
    try {
        $parsed = ConvertTo-UrHashtable -Value ([System.IO.File]::ReadAllText($SelectedFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        if ($parsed -is [System.Collections.IDictionary]) { return $parsed }
    } catch { }
    return @{}
}

function Invoke-ApplySwitch {
    param($State, $Current, [string]$Reason, [object[]]$Queue)
    $t0 = Get-NowEpoch
    $currentLabel = 'None'
    if ($Current -is [System.Collections.IDictionary]) {
        $cp = Get-UrValue -Object $Current -Key 'provider_client_id'
        if ($cp) { $currentLabel = [string]$cp }
    }
    Write-ExitLog "APPLY-SWITCH start reason=$Reason current=$currentLabel"
    $r = Invoke-UrApi -Path '/network/proxies' -Method 'GET' -BaseDir $BaseDir
    if ($r -is [System.Collections.IDictionary]) {
        $existing = $r['proxies']
        if ($null -eq $existing -or @($existing).Count -eq 0) { $existing = $r['clients'] }
        if ($null -ne $existing) {
            foreach ($c in @($existing)) {
                if ($null -eq $c) { continue }
                $oldId = Get-UrValue -Object $c -Key 'client_id'
                $rr = Invoke-UrApi -Path '/network/remove-client' -Body @{ client_id = $oldId } -Method 'POST' -BaseDir $BaseDir
                $ok = $false
                if ($rr -is [System.Collections.IDictionary]) {
                    if (-not $rr['error'] -and -not $rr['_http'] -and -not $rr['_error']) { $ok = $true }
                }
                $oldShort = [string]$oldId
                if ($oldShort.Length -gt 8) { $oldShort = $oldShort.Substring(0, 8) }
                Write-ExitLog ("  removed client {0} ok={1}" -f $oldShort, $ok)
            }
        }
    }
    if (-not ($State.Contains('failed') -and $State['failed'] -is [System.Collections.IDictionary])) { $State['failed'] = @{} }
    if (-not ($State.Contains('switches') -and $null -ne $State['switches'])) { $State['switches'] = @() }
    if (-not ($State['switches'] -is [System.Array])) { $State['switches'] = @($State['switches']) }
    $failed = $State['failed']
    $tries = 0
    foreach ($cand in @($Queue)) {
        if ($tries -ge $MaxAttemptsPerSwitch) { break }
        if ($null -eq $cand) { continue }
        $providerId = Get-UrValue -Object $cand -Key 'provider_client_id'
        if (-not $providerId) { continue }
        $providerId = [string]$providerId
        $lastFail = 0
        if ($failed.Contains($providerId)) { $lastFail = [int64]$failed[$providerId] }
        if (((Get-NowEpoch) - $lastFail) -lt $FailedCandidateCooldownS) { continue }
        $tries++
        $candCountry = Get-UrValue -Object $cand -Key 'country'
        $shortId = $providerId
        if ($shortId.Length -gt 8) { $shortId = $shortId.Substring(0, 8) }
        $authBody = @{
            proxy_config = @{
                initial_device_state = @{
                    location = @{
                        connect_location_id = @{ client_id = $providerId }
                    }
                }
            }
        }
        $res = Invoke-UrApi -Path '/network/auth-client' -Body $authBody -Method 'POST' -BaseDir $BaseDir
        $pcr = $null
        if ($res -is [System.Collections.IDictionary]) { $pcr = $res['proxy_config_result'] }
        $createFail = $true
        if ($res -is [System.Collections.IDictionary] -and -not $res['error'] -and -not $res['_http'] -and -not $res['_error'] -and $pcr) {
            $createFail = $false
        }
        if ($createFail) {
            $msg = Get-UrFailureMessage -Result $res
            if ($msg.Length -gt 100) { $msg = $msg.Substring(0, 100) }
            Write-ExitLog "  candidate $candCountry $shortId create failed: $msg"
            $failed[$providerId] = Get-NowEpoch
            continue
        }
        $url = [string](Get-UrValue -Object $pcr -Key 'https_proxy_url')
        if (-not $url) {
            Write-ExitLog "  candidate $candCountry $shortId create failed: no https_proxy_url"
            $failed[$providerId] = Get-NowEpoch
            continue
        }
        $pr = Invoke-ProbeOnce -ProxyUrl $url
        if ($pr['kind'] -ne 'ok') {
            $errShort = [string]$pr['err']
            if ($errShort.Length -gt 80) { $errShort = $errShort.Substring(0, 80) }
            Write-ExitLog "  candidate $candCountry $shortId probe failed: $($pr['kind']) $errShort"
            $resClientId = Get-UrValue -Object $res -Key 'client_id'
            [void](Invoke-UrApi -Path '/network/remove-client' -Body @{ client_id = $resClientId } -Method 'POST' -BaseDir $BaseDir)
            $failed[$providerId] = Get-NowEpoch
            continue
        }
        try {
            $hp = Convert-ProxyUrlToHostPort -Url $url
            if ($null -eq $hp) { throw 'https_proxy_url 解析失败' }
            Update-ConfigOutbound -ServerHost $hp.Host -ServerPort $hp.Port
            $cfgPath = Join-Path $BaseDir 'config.json'
            Write-UrText -Path $UrlFile -Text ($url + "`n")
            $newClientId = Get-UrValue -Object $res -Key 'client_id'
            $candCity = Get-UrValue -Object $cand -Key 'city'
            $candAsn = Get-UrValue -Object $cand -Key 'asn'
            $sel = [ordered]@{
                provider_client_id = $providerId
                country = $candCountry
                city = $candCity
                asn = $candAsn
                proxy_id = Get-UrValue -Object $pcr -Key 'proxy_id'
                client_id = $newClientId
                proxy_host = Get-UrValue -Object $pcr -Key 'proxy_host'
                https_proxy_port = Get-UrValue -Object $pcr -Key 'https_proxy_port'
                selected_at = (Get-Date).ToString('yyyy-MM-dd')
            }
            Write-UrJson -Path $SelectedFile -Object $sel
        } catch {
            Write-ExitLog "  candidate $candCountry $shortId write failed: $($_.Exception.Message)"
            $failed[$providerId] = Get-NowEpoch
            continue
        }
        $chk = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('check', '-c', (Join-Path $BaseDir 'config.json')) -TimeoutSeconds 120
        if ($chk.ExitCode -ne 0) {
            Write-ExitLog '  sing-box check failed after writing config; ABORT'
            return $false
        }
        $restart = Restart-UrLocalSingBox -BaseDir $BaseDir -SingBox $SingBox -Port $Port
        if (-not $restart.Ok -and $restart.WasRunning) {
            Write-ExitLog ('  restart sing-box failed: ' + $restart.Error)
        }
        $now = Get-NowEpoch
        $sw = @($State['switches'])
        $sw += $now
        $State['switches'] = $sw
        $State['last_switch_ts'] = $now
        $State['rounds'] = @()
        $candCity = Get-UrValue -Object $cand -Key 'city'
        $candAsn = Get-UrValue -Object $cand -Key 'asn'
        Write-ExitLog "APPLY-SWITCH ok -> $candCountry $shortId ($candCity, $candAsn) in $((Get-NowEpoch) - $t0)s"
        return $true
    }
    Write-ExitLog 'APPLY-SWITCH failed: no candidate worked'
    return $false
}

$state = Import-ExitState

if ((Get-UrLocalProxyPid -BaseDir $BaseDir) -le 0) {
    Write-ExitLog 'service_down: local sing-box not active; skip provider decision'
    Save-ExitState -State $state
    $downSummary = [ordered]@{
        service_active = $false
        trigger = $null
        dry_run = (-not $Apply)
    }
    Write-Output (ConvertTo-Json -InputObject $downSummary -Depth 10 -Compress)
    exit 0
}

try {
    $url = Get-ProxyUrl
} catch {
    Write-ExitLog ('error: ' + $_.Exception.Message)
    exit 1
}

$probes = @()
for ($i = 0; $i -lt $ProbesPerRound; $i++) {
    $probes += Invoke-ExitProbe -ProxyUrl $ServiceProxy
}
$direct = Invoke-ExitProbe -ProxyUrl $url
$directDead = ($direct['kind'] -eq 'dead')
$round = [ordered]@{
    ts = Get-NowEpoch
    probes = $probes
    direct_dead = $directDead
}
$curRounds = @()
if ($state.Contains('rounds') -and $null -ne $state['rounds']) { $curRounds = @($state['rounds']) }
$curRounds += $round
$state['rounds'] = $curRounds

$kinds = @()
$secs = @()
foreach ($p in $probes) {
    $kinds += $p['kind']
    $secs += $p['sec']
}
$kindsItems = @()
foreach ($k in $kinds) { $kindsItems += ("'" + [string]$k + "'") }
$kindsText = '[' + ($kindsItems -join ', ') + ']'
Write-ExitLog ("round {0} secs={1} direct={2}" -f $kindsText, (Format-PyList -Value $secs), $direct['kind'])

$eval = Get-ExitEvaluation -State $state
$reason = $eval.Reason
$cooled = $eval.Cooled
$sel = Get-SelectedRecord
$currentProvider = ''
if ($sel -is [System.Collections.IDictionary]) {
    $cp = Get-UrValue -Object $sel -Key 'provider_client_id'
    if ($null -ne $cp) { $currentProvider = [string]$cp }
}
$queue = @(Get-CandidateQueue -CurrentProvider $currentProvider)
if ($reason) {
    if ($cooled) {
        Write-ExitLog "would switch ($reason) but cooling down; not switching"
    } else {
        $qSlice = @($queue | Select-Object -First $MaxAttemptsPerSwitch)
        $nxt = @()
        foreach ($c in $qSlice) {
            $cid = [string]$c['provider_client_id']
            if ($cid.Length -gt 8) { $cid = $cid.Substring(0, 8) }
            $nxt += ("$($c['country']):$cid")
        }
        Write-ExitLog ("WOULD-SWITCH reason={0} candidates=[{1}]" -f $reason, ($nxt -join ', '))
        if ($Apply) {
            [void](Invoke-ApplySwitch -State $state -Current $sel -Reason $reason -Queue $queue)
        }
    }
}

Save-ExitState -State $state

$candIds = @()
$qSliceOut = @($queue | Select-Object -First $MaxAttemptsPerSwitch)
foreach ($c in $qSliceOut) { $candIds += $c['provider_client_id'] }
$summary = [ordered]@{
    kinds = $kinds
    secs = $secs
    direct = $direct['kind']
    direct_dead = $directDead
    trigger = $reason
    dry_run = (-not $Apply)
    candidates = $candIds
}
Write-Output (ConvertTo-Json -InputObject $summary -Depth 10 -Compress)
