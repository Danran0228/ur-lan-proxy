# select-exit.ps1 — 测速优选 URnetwork provider（移植 scripts/select-exit.py）
# 用法: select-exit.ps1 [-TopPerCountry 2] [-Countries JP,KR,TW,SG] [-Pace 13]
# location id 动态从公开 API /network/provider-locations 查询；不硬编码。
# 每个候选：auth-client 建临时 proxy → curl.exe 探测 → remove-client；结果写 select-results.json。
# 不打印令牌/API key。
[CmdletBinding()]
param(
    [int]$TopPerCountry = 2,
    [string]$Countries = 'JP,KR,TW,SG',
    [double]$Pace = 13
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-UrTls

$BaseDir = Get-UrBaseDir
$outPath = Join-Path $BaseDir 'select-results.json'
$Culture = [System.Globalization.CultureInfo]::InvariantCulture
$CurlExe = Get-UrCurlPath

function Get-NowSeconds {
    return ([double]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())) / 1000.0
}

function Invoke-CurlStats {
    param(
        [Parameter(Mandatory = $true)][string]$ProxyUrl,
        [Parameter(Mandatory = $true)][string]$Target,
        [int]$MaxTime = 30,
        [string[]]$Extra = @()
    )
    $curlArgs = @('-4', '-sS', '-m', [string]$MaxTime, '-x', $ProxyUrl,
        '-w', '\n__STATS__ %{http_code} %{time_total} %{size_download} %{speed_download}')
    if ($Extra.Count -gt 0) { $curlArgs += $Extra }
    $curlArgs += $Target
    $r = Invoke-ProcessCapture -FilePath $CurlExe -Arguments $curlArgs -TimeoutSeconds ($MaxTime + 6)
    if ($r.TimedOut) { return @{ ok = $false; error = 'timeout' } }
    $out = [string]$r.StdOut
    $idx = $out.LastIndexOf('__STATS__ ')
    if ($idx -lt 0) {
        $err = ([string]$r.StdErr).Trim()
        if (-not $err) { $err = 'no output' }
        if ($err.Length -gt 160) { $err = $err.Substring(0, 160) }
        return @{ ok = $false; error = $err }
    }
    $body = $out.Substring(0, $idx)
    $stats = $out.Substring($idx + 10).Trim()
    $parts = $stats -split '\s+'
    if ($parts.Count -lt 4) {
        $short = $stats
        if ($short.Length -gt 80) { $short = $short.Substring(0, 80) }
        return @{ ok = $false; error = ('bad stats: ' + $short) }
    }
    try {
        $code = [int]::Parse($parts[0], $Culture)
        $total = [double]::Parse($parts[1], $Culture)
        $size = [double]::Parse($parts[2], $Culture)
        $speed = [double]::Parse($parts[3], $Culture)
    } catch {
        $short = $stats
        if ($short.Length -gt 80) { $short = $short.Substring(0, 80) }
        return @{ ok = $false; error = ('bad stats: ' + $short) }
    }
    return @{ ok = $true; body = $body; code = $code; total = $total; size = $size; speed = $speed }
}

function Invoke-SelectProbe {
    param([Parameter(Mandatory = $true)][string]$ProxyUrl)
    $rec = [ordered]@{}
    $st = Invoke-CurlStats -ProxyUrl $ProxyUrl -Target 'https://api.bringyour.com/my-ip-info' -MaxTime 18
    if (-not $st.ok -or $st.code -ne 200) {
        if ($st.ok) { $rec['error'] = "HTTP $($st.code)" } else { $rec['error'] = $st.error }
        return $rec
    }
    try {
        $d = ConvertTo-UrHashtable -Value ($st.body | ConvertFrom-Json)
        $info = Get-UrValue -Object $d -Key 'info'
        $loc = Get-UrValue -Object $info -Key 'location'
        $countryObj = Get-UrValue -Object $loc -Key 'country'
        $asnObj = Get-UrValue -Object $info -Key 'asn'
        $rec['exit_ip'] = Get-UrValue -Object $info -Key 'ip'
        $rec['city'] = Get-UrValue -Object $loc -Key 'city'
        $rec['country'] = Get-UrValue -Object $countryObj -Key 'code'
        $rec['asn_org'] = Get-UrValue -Object $asnObj -Key 'organization'
        $rec['connected'] = Get-UrValue -Object $d -Key 'connected_to_network'
    } catch {
        $msg = $_.Exception.Message
        if ($msg.Length -gt 120) { $msg = $msg.Substring(0, 120) }
        $rec['error'] = 'parse: ' + $msg
        return $rec
    }
    $lats = @($null, $null)
    for ($i = 0; $i -lt 2; $i++) {
        $s = Invoke-CurlStats -ProxyUrl $ProxyUrl -Target 'https://www.gstatic.com/generate_204' -MaxTime 12
        if ($s.ok -and $s.code -eq 204) {
            $lats[$i] = [int][Math]::Round([double]$s.total * 1000)
        } else {
            $lats[$i] = $null
        }
    }
    $rec['lat_ms'] = $lats
    $s = Invoke-CurlStats -ProxyUrl $ProxyUrl -Target 'https://speed.cloudflare.com/__down?bytes=3000000' -MaxTime 30
    if ($s.ok -and ($s.code -eq 200 -or $s.code -eq 206) -and $s.size -gt 0) {
        $rec['dl_mbps'] = [Math]::Round([double]$s.speed * 8 / 1e6, 2)
        $rec['dl_size'] = [long]$s.size
    } else {
        $rec['dl_mbps'] = $null
    }
    return $rec
}

function Get-ActiveClients {
    $r = Invoke-UrApi -Path '/network/proxies' -Method 'GET' -BaseDir $BaseDir
    if ($r -is [System.Collections.IDictionary]) {
        $list = $r['proxies']
        if ($null -eq $list -or @($list).Count -eq 0) { $list = $r['clients'] }
        if ($null -ne $list) { return @($list) }
    }
    return @()
}

function Remove-UrClient {
    param([string]$ClientId)
    for ($i = 0; $i -lt 3; $i++) {
        $r = Invoke-UrApi -Path '/network/remove-client' -Body @{ client_id = $ClientId } -Method 'POST' -BaseDir $BaseDir
        if ($r -is [System.Collections.IDictionary]) {
            if (-not $r['error'] -and -not $r['_http'] -and -not $r['_error']) { return $true }
        }
        if ($i -lt 2) { Start-Sleep -Seconds 2 }
    }
    return $false
}

function Get-BalanceLine {
    try {
        $r = Invoke-UrApi -Path '/subscription/balance' -Method 'GET' -BaseDir $BaseDir
        if (-not ($r -is [System.Collections.IDictionary])) { return 'balance: unknown' }
        if ($r['_http'] -or $r['_error'] -or $r['error']) { return 'balance: unknown' }
        $start = Get-UrValue -Object $r -Key 'start_balance_byte_count'
        $rem = Get-UrValue -Object $r -Key 'balance_byte_count'
        if ($null -eq $start -or $null -eq $rem) { return 'balance: unknown' }
        $startGib = [double]$start / [Math]::Pow(1024, 3)
        $remGib = [double]$rem / [Math]::Pow(1024, 3)
        $label = Get-UrValue -Object $r -Key 'plan_label'
        if (-not $label) { $label = 'Unknown' }
        $remText = $remGib.ToString('F2', $Culture)
        $startText = $startGib.ToString('F2', $Culture)
        return ('balance: ' + $remText + ' / ' + $startText + ' GiB left (' + [string]$label + ')')
    } catch {
        return 'balance: unknown'
    }
}

function Get-CountryLocations {
    $r = Invoke-UrApi -Path '/network/provider-locations' -Method 'GET' -BaseDir $BaseDir
    $out = @{}
    $locations = @()
    if ($r -is [System.Collections.IDictionary]) {
        if ($null -ne $r['locations']) { $locations = @($r['locations']) }
    }
    foreach ($loc in $locations) {
        if ($null -eq $loc) { continue }
        $cc = ([string](Get-UrValue -Object $loc -Key 'country_code')).Trim().ToUpperInvariant()
        $ltype = [string](Get-UrValue -Object $loc -Key 'location_type')
        $lid = Get-UrValue -Object $loc -Key 'location_id'
        if ($ltype -eq 'country' -and $cc -and $lid) {
            $out[$cc] = $lid
        }
    }
    return $out
}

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

function Format-ListText {
    param($Value)
    if ($null -eq $Value) { return 'None' }
    $items = @()
    foreach ($v in @($Value)) {
        if ($null -eq $v) { $items += 'None' } else { $items += [string]$v }
    }
    return ('[' + ($items -join ', ') + ']')
}

function Copy-OrderedRecord {
    param($Source)
    $rec = [ordered]@{}
    if ($Source -is [System.Collections.IDictionary]) {
        foreach ($k in @($Source.Keys)) { $rec[$k] = $Source[$k] }
    }
    return $rec
}

try {
    $apiKey = Get-UrApiKey -BaseDir $BaseDir
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

$countryCodes = @(($Countries -split ',') | ForEach-Object { $_.Trim().ToUpperInvariant() } | Where-Object { $_ })
$locs = Get-CountryLocations
$missing = @()
foreach ($cc in $countryCodes) {
    if (-not $locs.ContainsKey($cc)) { $missing += $cc }
}
if ($missing.Count -gt 0) {
    $avail = @($locs.Keys | Sort-Object) -join ','
    Write-Host ("no location id for: {0}; available: {1}" -f ($missing -join ','), $avail) -ForegroundColor Red
    exit 1
}

$cands = @()
foreach ($cc in $countryCodes) {
    $body = @{
        specs = @(@{ location_id = $locs[$cc] })
        count = 30
        rank_mode = 'quality'
        ip_family = 'v4-capable'
    }
    $r = Invoke-UrApi -Path '/network/find-providers2' -Body $body -Method 'POST' -BaseDir $BaseDir
    $provs = @()
    if ($r -is [System.Collections.IDictionary]) {
        if ($null -ne $r['providers']) { $provs = @($r['providers']) }
    }
    $sorted = @($provs | Where-Object { $null -ne $_ } | Sort-Object @{
            Expression = {
                $t = Get-UrValue -Object $_ -Key 'tier'
                if ($null -ne $t) { return [double]$t } else { return 0.0 }
            }
            Ascending = $true
        }, @{
            Expression = {
                $v = Get-UrValue -Object $_ -Key 'estimated_bytes_per_second'
                if ($null -ne $v) { return [double]$v } else { return 0.0 }
            }
            Descending = $true
        })
    $limit = [Math]::Min($TopPerCountry, $sorted.Count)
    for ($j = 0; $j -lt $limit; $j++) {
        $p = $sorted[$j]
        $cands += [ordered]@{
            country = $cc
            client_id = [string](Get-UrValue -Object $p -Key 'client_id')
            tier = Get-UrValue -Object $p -Key 'tier'
            est_bps = Get-UrValue -Object $p -Key 'estimated_bytes_per_second'
        }
    }
}
Write-Host ("candidates: {0}" -f $cands.Count)
Write-Host (Get-BalanceLine)

# 免费档每账号只允许 1 个 active proxy：测速前先移除现有 client 腾出名额
# （否则 auth-client 会报 client_limit_exceeded，全部候选 CREATE-FAIL）
$existing = @(Get-ActiveClients)
if ($existing.Count -gt 0) {
    foreach ($p in $existing) {
        $oldCid = [string](Get-UrValue -Object $p -Key 'client_id')
        if ($oldCid) {
            $ok = Remove-UrClient -ClientId $oldCid
            $tag = $oldCid
            if ($tag.Length -gt 8) { $tag = $tag.Substring(0, 8) }
            Write-Host ('removing existing active client ' + $tag + ' ok=' + $ok)
        }
    }
}

$results = @()
$lastCreate = 0.0
$total = $cands.Count
for ($i = 0; $i -lt $total; $i++) {
    $cand = $cands[$i]
    $now = Get-NowSeconds
    $wait = $Pace - ($now - $lastCreate)
    if ($wait -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($wait * 1000)) }
    $authBody = @{
        proxy_config = @{
            initial_device_state = @{
                location = @{
                    connect_location_id = @{ client_id = $cand['client_id'] }
                }
            }
        }
    }
    $res = Invoke-UrApi -Path '/network/auth-client' -Body $authBody -Method 'POST' -BaseDir $BaseDir
    $lastCreate = Get-NowSeconds
    $pcr = $null
    if ($res -is [System.Collections.IDictionary]) { $pcr = $res['proxy_config_result'] }
    $createFail = $false
    if (-not ($res -is [System.Collections.IDictionary])) {
        $createFail = $true
    } elseif ($res['error'] -or $res['_error'] -or $res['_http'] -or (-not $pcr)) {
        $createFail = $true
    }
    $cidShort = [string]$cand['client_id']
    if ($cidShort.Length -gt 8) { $cidShort = $cidShort.Substring(0, 8) }
    if ($createFail) {
        $msg = ''
        if ($res -is [System.Collections.IDictionary]) {
            foreach ($k in @('error', '_error', '_http')) {
                if (-not $msg -and $res[$k]) { $msg = [string]$res[$k] }
            }
        }
        if (-not $msg) { $msg = 'no proxy_config_result' }
        if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
        $rec = Copy-OrderedRecord -Source $cand
        $rec['error'] = 'create: ' + $msg
        $results += $rec
        $shortMsg = $msg
        if ($shortMsg.Length -gt 120) { $shortMsg = $shortMsg.Substring(0, 120) }
        Write-Host ("[{0}/{1}] {2} {3} CREATE-FAIL {4}" -f ($i + 1), $total, $cand['country'], $cidShort, $shortMsg)
        Write-UrJson -Path $outPath -Object @($results)
        continue
    }

    $url = [string](Get-UrValue -Object $pcr -Key 'https_proxy_url')
    $cid = $null
    if ($res -is [System.Collections.IDictionary]) { $cid = $res['client_id'] }
    if (-not $cid) { $cid = Get-UrValue -Object $pcr -Key 'client_id' }
    $rec = Copy-OrderedRecord -Source $cand
    $pcrRec = [ordered]@{}
    foreach ($k in @('proxy_host', 'https_proxy_port', 'http_proxy_port', 'proxy_id')) {
        $pcrRec[$k] = Get-UrValue -Object $pcr -Key $k
    }
    $rec['pcr'] = $pcrRec
    $probeRec = $null
    $removed = $false
    try {
        try {
            $probeRec = Invoke-SelectProbe -ProxyUrl $url
        } catch {
            $probeRec = [ordered]@{ error = $_.Exception.Message }
        }
    } finally {
        $removed = Remove-UrClient -ClientId ([string]$cid)
    }
    if ($null -ne $probeRec) {
        foreach ($k in @($probeRec.Keys)) { $rec[$k] = $probeRec[$k] }
    }
    $rec['removed'] = $removed
    $results += $rec
    if ($rec.Contains('exit_ip') -and $rec['exit_ip']) { $okTag = 'OK' } else { $okTag = 'FAIL' }
    Write-Host ("[{0}/{1}] {2} {3} {4} {5} {6} lat={7} mbps={8} err={9}" -f ($i + 1), $total, $cand['country'], $cidShort, $okTag, $rec['city'], $rec['asn_org'], (Format-ListText -Value $rec['lat_ms']), $rec['dl_mbps'], $rec['error'])
    Write-UrJson -Path $outPath -Object @($results)
}

if ($results.Count -eq 0) {
    Write-UrJson -Path $outPath -Object @()
}

$alive = @($results | Where-Object { $null -ne $_ -and $_['exit_ip'] })
$aliveSorted = @($alive | Sort-Object @{ Expression = { Get-MinLat -Record $_ } }, @{ Expression = { Get-DlScore -Record $_ } })
Write-Host ''
Write-Host ("=== SUMMARY alive: {0} / {1}" -f $aliveSorted.Count, $results.Count)
foreach ($r in $aliveSorted) {
    Write-Host ("  {0} {1} {2} {3} lat {4} mbps {5}" -f $r['country'], $r['client_id'], $r['city'], $r['asn_org'], (Format-ListText -Value $r['lat_ms']), $r['dl_mbps'])
}
