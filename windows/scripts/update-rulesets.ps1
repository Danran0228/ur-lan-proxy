# update-rulesets.ps1 — 更新 Windows 版 ur-lan-proxy 的 CN 分流规则集
# 移植 scripts/update-rulesets.sh：下载 SagerNet release 数据库 → sha256 校验 →
# sing-box 导出 → rule-set 编译 → 替换（失败回滚）→ config.json check → 若本机 sing-box 在跑则重启。
# 用法: powershell -NoProfile -ExecutionPolicy Bypass -File update-rulesets.ps1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-UrTls

$BaseDir = Get-UrBaseDir
$RsDir = Join-Path $BaseDir 'rule-sets'
$LogFile = Join-Path $BaseDir 'update-rulesets.log'
$workDir = $null
$script:RestartOnRollback = $false
$script:CustomCompiled = $false
$CurlExe = Get-UrCurlPath

function Write-Log {
    param([string]$Message)
    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $Message
    try {
        $enc = New-Object System.Text.UTF8Encoding -ArgumentList $false
        [System.IO.File]::AppendAllText($LogFile, $line + "`n", $enc)
    } catch { }
    Write-Host $Message
}

function Get-LatestReleaseTag {
    param([string]$Repo)
    $headers = @{ 'User-Agent' = 'ur-lan-proxy' }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/SagerNet/$Repo/releases/latest" -Headers $headers -Method Get -TimeoutSec 30
    $tag = [string]$rel.tag_name
    if (-not $tag) { throw "GitHub release 缺少 tag_name: $Repo" }
    return $tag
}

function Get-RemoteFile {
    param([string]$Url, [string]$OutPath)
    $mirrors = @("https://ghproxy.net/$Url", "https://gh-proxy.com/$Url", $Url)
    foreach ($m in $mirrors) {
        if (Test-Path -LiteralPath $OutPath) { Remove-Item -LiteralPath $OutPath -Force -ErrorAction SilentlyContinue }
        $r = Invoke-ProcessCapture -FilePath $CurlExe -Arguments @('-fsSL', '-m', '60', '-o', $OutPath, $m) -TimeoutSeconds 70
        if ($r.ExitCode -eq 0 -and (Test-Path -LiteralPath $OutPath) -and (Get-Item -LiteralPath $OutPath).Length -gt 0) {
            return $true
        }
    }
    return $false
}

function Build-RuleSet {
    param(
        [string]$Repo,
        [string]$Asset,
        [string]$Category,
        [string]$Kind,
        [string]$OutName
    )
    $tag = Get-LatestReleaseTag -Repo $Repo
    $base = "https://github.com/SagerNet/$Repo/releases/download/$tag"
    $assetPath = Join-Path $workDir $Asset
    $sumPath = $assetPath + '.sha256sum'
    if (-not (Get-RemoteFile -Url "$base/$Asset" -OutPath $assetPath)) { throw "下载失败: $Asset" }
    if (-not (Get-RemoteFile -Url "$base/$Asset.sha256sum" -OutPath $sumPath)) { throw "下载失败: $Asset.sha256sum" }

    $sumText = [System.IO.File]::ReadAllText($sumPath, [System.Text.Encoding]::UTF8).Trim()
    if (-not $sumText) { throw "sha256sum 为空: $Asset" }
    $expected = ($sumText -split '\s+')[0].ToLowerInvariant()
    $actual = (Get-FileHash -LiteralPath $assetPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { throw "sha256 校验失败: $Asset" }

    $jsonPath = Join-Path $workDir ($OutName + '.json')
    $srsPath = Join-Path $workDir ($OutName + '.srs')
    if ($Kind -eq 'geosite') {
        $r = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('geosite', '-f', $assetPath, 'export', $Category, '-o', $jsonPath) -TimeoutSeconds 180
    } else {
        $r = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('geoip', '-f', $assetPath, 'export', $Category, '-o', $jsonPath) -TimeoutSeconds 180
    }
    if ($r.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $jsonPath)) {
        $msg = ([string]$r.StdErr + ' ' + [string]$r.StdOut).Trim()
        if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) }
        throw "sing-box $Kind 导出失败: $msg"
    }
    $r = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('rule-set', 'compile', $jsonPath, '-o', $srsPath) -TimeoutSeconds 180
    if ($r.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $srsPath)) {
        $msg = ([string]$r.StdErr + ' ' + [string]$r.StdOut).Trim()
        if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) }
        throw "sing-box rule-set compile 失败: $msg"
    }
    return $srsPath
}

function Invoke-Rollback {
    param([string]$Reason)
    if ($script:HaveOld) {
        Copy-Item -LiteralPath $script:OldGs -Destination $script:RsSite -Force
        Copy-Item -LiteralPath $script:OldGp -Destination $script:RsIp -Force
    } else {
        Remove-Item -LiteralPath $script:RsSite -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:RsIp -Force -ErrorAction SilentlyContinue
    }
    if ($script:CustomCompiled) {
        if ($script:HaveOldCustom) {
            Copy-Item -LiteralPath $script:OldCustom -Destination $script:RsCustom -Force
        } else {
            Remove-Item -LiteralPath $script:RsCustom -Force -ErrorAction SilentlyContinue
        }
    }
    if ($script:HaveOld) {
        Write-Log "FAIL $Reason; rolled back"
    } else {
        Write-Log "FAIL $Reason; removed partial rule-sets"
    }
    if ($script:RestartOnRollback -and $script:WasRunning) {
        $rr = Restart-UrLocalSingBox -BaseDir $BaseDir -SingBox $SingBox -Port $script:Port
        if ($rr.Ok) {
            Write-Log 'restart after rollback ok'
        } else {
            Write-Log ('restart after rollback failed: ' + $rr.Error)
        }
    }
    exit 1
}

try {
    New-Item -ItemType Directory -Path $BaseDir -Force | Out-Null
    New-Item -ItemType Directory -Path $RsDir -Force | Out-Null

    $SingBox = Find-UrSingBox -BaseDir $BaseDir
    $resolvedSb = Resolve-UrSingBoxPath -InputPath $SingBox
    if (-not $resolvedSb) { throw "找不到可执行的 sing-box: $SingBox" }
    $SingBox = $resolvedSb

    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) ('ur-lan-proxy-rs-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $workDir -Force | Out-Null

    # 自定义规则集源文件：不存在时创建默认空集合；不覆盖用户已有文件
    $customSrc = Join-Path $RsDir 'custom-cn.json'
    if (-not (Test-Path -LiteralPath $customSrc)) {
        $defaultCustom = '{' + "`n" + '  "version": 1,' + "`n" + '  "rules": []' + "`n" + '}' + "`n"
        Write-UrText -Path $customSrc -Text $defaultCustom
        Write-Log 'custom-cn.json not found; created default empty rule-set'
    }

    Write-Host '--- 下载并编译 geosite-cn ...'
    try {
        $gs = Build-RuleSet -Repo 'sing-geosite' -Asset 'geosite-cn.db' -Category 'geolocation-cn' -Kind 'geosite' -OutName 'geosite-cn'
    } catch {
        Write-Log ("FAIL geosite-cn update (kept old): " + $_.Exception.Message)
        exit 1
    }
    Write-Host '--- 下载并编译 geoip-cn ...'
    try {
        $gp = Build-RuleSet -Repo 'sing-geoip' -Asset 'geoip-cn.db' -Category 'cn' -Kind 'geoip' -OutName 'geoip-cn'
    } catch {
        Write-Log ("FAIL geoip-cn update (kept old): " + $_.Exception.Message)
        exit 1
    }

    $script:RsSite = Join-Path $RsDir 'geosite-cn.srs'
    $script:RsIp = Join-Path $RsDir 'geoip-cn.srs'
    $script:RsCustom = Join-Path $RsDir 'custom-cn.srs'

    # 自定义规则集：编译失败只记录并保留旧 custom-cn.srs，不中断官方规则集更新
    $customBuilt = Join-Path $workDir 'custom-cn.srs'
    $script:CustomCompiled = $false
    $customRes = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('rule-set', 'compile', $customSrc, '-o', $customBuilt) -TimeoutSeconds 180
    if ($customRes.ExitCode -eq 0 -and (Test-Path -LiteralPath $customBuilt) -and (Get-Item -LiteralPath $customBuilt).Length -gt 0) {
        $script:CustomCompiled = $true
    } else {
        Write-Log 'FAIL custom-cn compile (kept old)'
    }

    $script:HaveOld = $false
    if ((Test-Path -LiteralPath $script:RsSite) -and (Test-Path -LiteralPath $script:RsIp)) {
        $script:HaveOld = $true
        $script:OldGs = Join-Path $workDir 'old-geosite-cn.srs'
        $script:OldGp = Join-Path $workDir 'old-geoip-cn.srs'
        Copy-Item -LiteralPath $script:RsSite -Destination $script:OldGs -Force
        Copy-Item -LiteralPath $script:RsIp -Destination $script:OldGp -Force
    }

    $script:HaveOldCustom = (Test-Path -LiteralPath $script:RsCustom)
    if ($script:HaveOldCustom) {
        $script:OldCustom = Join-Path $workDir 'old-custom-cn.srs'
        Copy-Item -LiteralPath $script:RsCustom -Destination $script:OldCustom -Force
    }

    Copy-Item -LiteralPath $gs -Destination $script:RsSite -Force
    Copy-Item -LiteralPath $gp -Destination $script:RsIp -Force
    if ($script:CustomCompiled) {
        Copy-Item -LiteralPath $customBuilt -Destination $script:RsCustom -Force
    }

    $script:Port = 7890
    $confPort = 0
    $confVal = Get-UrConfValue -Name 'PORT' -Default '' -BaseDir $BaseDir
    if ([int]::TryParse($confVal, [ref]$confPort) -and $confPort -gt 0) { $script:Port = $confPort }

    $cfgPath = Join-Path $BaseDir 'config.json'
    if (Test-Path -LiteralPath $cfgPath) {
        $chk = Invoke-ProcessCapture -FilePath $SingBox -Arguments @('check', '-c', $cfgPath) -TimeoutSeconds 120
        if ($chk.ExitCode -ne 0) {
            $msg = ([string]$chk.StdErr + ' ' + [string]$chk.StdOut).Trim()
            if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) }
            Invoke-Rollback -Reason ("sing-box check after update: " + $msg)
        }
    }

    $script:WasRunning = ((Get-UrLocalProxyPid -BaseDir $BaseDir) -gt 0)
    if ($script:WasRunning) {
        $script:RestartOnRollback = $true
        Write-Host '--- 本机 sing-box 正在运行，重启使新规则集生效 ...'
        $restart = Restart-UrLocalSingBox -BaseDir $BaseDir -SingBox $SingBox -Port $script:Port
        if (-not $restart.Ok) {
            Invoke-Rollback -Reason ("sing-box restart after update: " + $restart.Error)
        }
        $script:RestartOnRollback = $false
    }

    $customLog = 'custom-cn=kept-old'
    if ($script:CustomCompiled) {
        $customLog = 'custom-cn=' + (Get-Item -LiteralPath $script:RsCustom).Length
    }
    Write-Log ("OK geosite-cn=" + (Get-Item -LiteralPath $script:RsSite).Length + " geoip-cn=" + (Get-Item -LiteralPath $script:RsIp).Length + " " + $customLog)
} catch {
    Write-Log ("FAIL " + $_.Exception.Message)
    exit 1
} finally {
    if ($workDir -and (Test-Path -LiteralPath $workDir)) {
        try { Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
