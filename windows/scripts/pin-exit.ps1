# pin-exit.ps1 — 把选定的 URnetwork provider 钉住为固定出口（移植 scripts/pin-exit.py）
# 用法: pin-exit.ps1 [-ProviderId <provider_client_id>]
# 不传 -ProviderId 时从 select-results.json 存活候选中取 (最小 lat_ms, -dl_mbps) 第一。
# 写入 config.json / url.txt / selected-exit.json；校验；若本机 sing-box 在跑则重启。不打印令牌。
[CmdletBinding()]
param(
    [string]$ProviderId = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-UrTls

$BaseDir = Get-UrBaseDir

function Get-MinLat {
    param($Record)
    $vals = @()
    foreach ($x in @(Get-UrValue -Object $Record -Key 'lat_ms')) {
        if ($null -ne $x) { $vals += [double]$x }
    }
    if ($vals.Count -eq 0) { return 99999.0 }
    return [double](($vals | Measure-Object -Minimum).Minimum)
}

function Get-DlScore {
    param($Record)
    $dl = Get-UrValue -Object $Record -Key 'dl_mbps'
    if ($null -eq $dl) { return 0.0 }
    return -[double]$dl
}

function Get-ConfPort {
    $port = 0
    $val = Get-UrConfValue -Name 'PORT' -Default '' -BaseDir $BaseDir
    if ([int]::TryParse($val, [ref]$port) -and $port -gt 0) { return $port }
    return 7890
}

try {
    [void](Get-UrApiKey -BaseDir $BaseDir)
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

$tplPath = Join-Path $BaseDir 'config.template.json'
if (-not (Test-Path -LiteralPath $tplPath)) {
    Write-Host "缺少模板 $tplPath（由 install.ps1 生成）" -ForegroundColor Red
    exit 1
}

$SingBox = Find-UrSingBox -BaseDir $BaseDir
$resolvedSb = Resolve-UrSingBoxPath -InputPath $SingBox
if (-not $resolvedSb) {
    Write-Host "找不到可执行的 sing-box: $SingBox" -ForegroundColor Red
    exit 1
}
$SingBox = $resolvedSb

if ($ProviderId) {
    $choice = @{ client_id = $ProviderId }
} else {
    $resPath = Join-Path $BaseDir 'select-results.json'
    if (-not (Test-Path -LiteralPath $resPath)) {
        Write-Host "没有 $resPath；请先运行 select-exit.ps1 或直接传 -ProviderId" -ForegroundColor Red
        exit 1
    }
    try {
        $parsed = ConvertTo-UrHashtable -Value ([System.IO.File]::ReadAllText($resPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
    } catch {
        Write-Host ("读取 $resPath 失败: " + $_.Exception.Message) -ForegroundColor Red
        exit 1
    }
    $resList = @()
    if ($parsed -is [System.Collections.IEnumerable] -and -not ($parsed -is [string]) -and -not ($parsed -is [System.Collections.IDictionary])) {
        $resList = @($parsed)
    } elseif ($null -ne $parsed) {
        $resList = @($parsed)
    }
    $alive = @($resList | Where-Object { $null -ne $_ -and $_['exit_ip'] -and $_['client_id'] })
    if ($alive.Count -eq 0) {
        Write-Host 'select-results.json 中没有存活候选' -ForegroundColor Red
        exit 1
    }
    $aliveSorted = @($alive | Sort-Object @{ Expression = { Get-MinLat -Record $_ } }, @{ Expression = { Get-DlScore -Record $_ } })
    $choice = $aliveSorted[0]
}

$providerClientId = [string](Get-UrValue -Object $choice -Key 'client_id')
if (-not $providerClientId) {
    Write-Host 'provider client_id 为空' -ForegroundColor Red
    exit 1
}
$countryLabel = '?'
$cityLabel = ''
$asnLabel = ''
if ($choice -is [System.Collections.IDictionary]) {
    if ($choice.Contains('country')) { $countryLabel = [string]$choice['country'] }
    if ($choice.Contains('city')) { $cityLabel = [string]$choice['city'] }
    if ($choice.Contains('asn_org')) { $asnLabel = [string]$choice['asn_org'] }
}
$pidShort = $providerClientId
if ($pidShort.Length -gt 8) { $pidShort = $pidShort.Substring(0, 8) }
Write-Host ("选中 provider: {0} {1} {2} {3}" -f $countryLabel, $cityLabel, $asnLabel, $pidShort)

# 免费档同时只能有 1 个 active proxy：先移除现有 client
$r = Invoke-UrApi -Path '/network/proxies' -Method 'GET' -BaseDir $BaseDir
if (-not ($r -is [System.Collections.IDictionary])) {
    Write-Host '查询现有代理失败: no response' -ForegroundColor Red
    exit 1
}
if ($r['error'] -or $r['_http'] -or $r['_error']) {
    Write-Host ("查询现有代理失败: " + (Get-UrFailureMessage -Result $r)) -ForegroundColor Red
    exit 1
}
$existing = $r['proxies']
if ($null -eq $existing -or @($existing).Count -eq 0) { $existing = $r['clients'] }
if ($null -ne $existing) {
    foreach ($c in @($existing)) {
        if ($null -eq $c) { continue }
        $oldId = [string](Get-UrValue -Object $c -Key 'client_id')
        $rr = Invoke-UrApi -Path '/network/remove-client' -Body @{ client_id = $oldId } -Method 'POST' -BaseDir $BaseDir
        $ok = $false
        if ($rr -is [System.Collections.IDictionary]) {
            if (-not $rr['error'] -and -not $rr['_http'] -and -not $rr['_error']) { $ok = $true }
        }
        $oldShort = $oldId
        if ($oldShort.Length -gt 8) { $oldShort = $oldShort.Substring(0, 8) }
        Write-Host ("  移除旧 client {0} ok={1}" -f $oldShort, $ok)
    }
}

$authBody = @{
    proxy_config = @{
        initial_device_state = @{
            location = @{
                connect_location_id = @{ client_id = $providerClientId }
            }
        }
    }
}
$res = Invoke-UrApi -Path '/network/auth-client' -Body $authBody -Method 'POST' -BaseDir $BaseDir
$pcr = $null
if ($res -is [System.Collections.IDictionary]) { $pcr = $res['proxy_config_result'] }
if (-not ($res -is [System.Collections.IDictionary]) -or $res['error'] -or $res['_error'] -or $res['_http'] -or (-not $pcr)) {
    Write-Host ("钉住失败: " + (Get-UrFailureMessage -Result $res)) -ForegroundColor Red
    exit 1
}

$url = [string](Get-UrValue -Object $pcr -Key 'https_proxy_url')
if (-not $url) {
    Write-Host 'https_proxy_url 解析失败' -ForegroundColor Red
    exit 1
}
try {
    $uri = New-Object System.Uri($url)
} catch {
    Write-Host 'https_proxy_url 解析失败' -ForegroundColor Red
    exit 1
}
$authority = $url
$schemeIdx = $url.IndexOf('://')
if ($schemeIdx -ge 0) { $authority = $url.Substring($schemeIdx + 3) }
$cut = $authority.IndexOfAny([char[]]@('/', '?', '#'))
if ($cut -ge 0) { $authority = $authority.Substring(0, $cut) }
if ($authority -notmatch ':(\d+)$') {
    Write-Host 'https_proxy_url 解析失败' -ForegroundColor Red
    exit 1
}
$serverHost = $uri.Host
$serverPort = [int]$Matches[1]
if (-not $serverHost -or $serverPort -le 0) {
    Write-Host 'https_proxy_url 解析失败' -ForegroundColor Red
    exit 1
}

$tplText = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
$cfgText = $tplText.Replace('__SERVER__', $serverHost).Replace('__SERVER_PORT__', [string]$serverPort)
try {
    $cfg = $cfgText | ConvertFrom-Json
} catch {
    Write-Host ("渲染 config 模板失败: " + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
$out = $null
foreach ($o in @($cfg.outbounds)) {
    if ($null -ne $o -and ($o.PSObject.Properties.Name -contains 'tag') -and [string]$o.tag -eq 'ur-out') {
        $out = $o
        break
    }
}
if ($null -eq $out) {
    Write-Host 'config 模板缺少 ur-out outbound' -ForegroundColor Red
    exit 1
}
if ($out.PSObject.Properties.Name -contains 'server') {
    $out.server = $serverHost
} else {
    $out | Add-Member -NotePropertyName server -NotePropertyValue $serverHost -Force
}
if ($out.PSObject.Properties.Name -contains 'server_port') {
    $out.server_port = $serverPort
} else {
    $out | Add-Member -NotePropertyName server_port -NotePropertyValue $serverPort -Force
}
if (-not ($out.PSObject.Properties.Name -contains 'tls') -or $null -eq $out.tls) {
    $out | Add-Member -NotePropertyName tls -NotePropertyValue ([pscustomobject]@{ enabled = $true; server_name = $serverHost }) -Force
} else {
    if ($out.tls.PSObject.Properties.Name -contains 'server_name') {
        $out.tls.server_name = $serverHost
    } else {
        $out.tls | Add-Member -NotePropertyName server_name -NotePropertyValue $serverHost -Force
    }
}

$cfgPath = Join-Path $BaseDir 'config.json'
$urlPath = Join-Path $BaseDir 'url.txt'
$selPath = Join-Path $BaseDir 'selected-exit.json'
$cfgJson = ConvertTo-Json -InputObject $cfg -Depth 10
Write-UrText -Path $cfgPath -Text ($cfgJson + "`n")
Write-UrText -Path $urlPath -Text ($url + "`n")

$newClientId = $null
if ($res -is [System.Collections.IDictionary]) { $newClientId = $res['client_id'] }
if (-not $newClientId) { $newClientId = Get-UrValue -Object $pcr -Key 'client_id' }
$sel = [ordered]@{
    provider_client_id = $providerClientId
    country = Get-UrValue -Object $choice -Key 'country'
    city = Get-UrValue -Object $choice -Key 'city'
    asn = Get-UrValue -Object $choice -Key 'asn_org'
    proxy_id = Get-UrValue -Object $pcr -Key 'proxy_id'
    client_id = $newClientId
    proxy_host = Get-UrValue -Object $pcr -Key 'proxy_host'
    https_proxy_port = Get-UrValue -Object $pcr -Key 'https_proxy_port'
    selected_at = (Get-Date).ToString('yyyy-MM-dd')
}
Write-UrJson -Path $selPath -Object $sel

$chk = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('check', '-c', $cfgPath) -TimeoutSeconds 120
if ($chk.ExitCode -ne 0) {
    $msg = ([string]$chk.StdErr + ' ' + [string]$chk.StdOut).Trim()
    if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) }
    Write-Host ('sing-box check 失败: ' + $msg) -ForegroundColor Red
    exit 1
}

$restartNote = '（本机 sing-box 未运行，下次 urproxy on 生效）'
$restartFailed = $false
if ((Get-UrLocalProxyPid -BaseDir $BaseDir) -gt 0) {
    $restart = Restart-UrLocalSingBox -BaseDir $BaseDir -SingBox $SingBox -Port (Get-ConfPort)
    if ($restart.Ok) {
        $restartNote = "，并重启本机 sing-box（PID $($restart.Pid)）"
    } else {
        $restartNote = "，但重启本机 sing-box 失败：" + $restart.Error
        $restartFailed = $true
    }
}
Write-Host ("已写入 {0}、{1}、{2}（出口 {3} {4} {5}）{6}" -f $cfgPath, $urlPath, $selPath, $countryLabel, $cityLabel, $asnLabel, $restartNote)
if ($restartFailed) { exit 1 }
