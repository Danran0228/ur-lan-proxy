# custom-cn.ps1 — 管理 Windows 版 ur-lan-proxy 的 custom-cn 自定义分流规则集（source 模式）
# 用法: custom-cn.ps1 list [-Type TYPE] | find <value> | test <domain|ip> | add <type> <value>
#       custom-cn.ps1 edit|modify <type> <old> <new> | delete|rm|remove <type> <value>
# 写操作自动 sing-box check -c config.json（失败回滚原 JSON）并重启本机 sing-box。
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-UrTls

$BaseDir = Get-UrBaseDir
$RuleSetsDir = Join-Path $BaseDir 'rule-sets'
$DataPath = Join-Path $RuleSetsDir 'custom-cn.json'
$ConfigPath = Join-Path $BaseDir 'config.json'
$Types = @('domain', 'domain_suffix', 'domain_keyword', 'ip_cidr')
$Invariant = [System.Globalization.CultureInfo]::InvariantCulture

function Fail {
    param([string]$Message, [int]$Code = 1)
    [Console]::Error.WriteLine($Message)
    exit $Code
}

function Show-CustomUsage {
    Write-Output @'
用法:
  custom-cn.ps1 list [-Type TYPE]
  custom-cn.ps1 find <value>
  custom-cn.ps1 test <domain|ip>
  custom-cn.ps1 add <type> <value>
  custom-cn.ps1 edit|modify <type> <old> <new>
  custom-cn.ps1 delete|rm|remove <type> <value>
  custom-cn.ps1 -Help | --help

类型 type: domain | domain_suffix | domain_keyword | ip_cidr
数据文件: %APPDATA%\ur-lan-proxy\rule-sets\custom-cn.json
写操作后自动执行 sing-box check -c config.json（失败回滚原 JSON）并重启本机 sing-box。
'@
}

function ConvertTo-CustomJsonString {
    param([string]$Text)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        if ($code -eq 34) { [void]$sb.Append('\"') }
        elseif ($code -eq 92) { [void]$sb.Append('\\') }
        elseif ($code -eq 8) { [void]$sb.Append('\b') }
        elseif ($code -eq 12) { [void]$sb.Append('\f') }
        elseif ($code -eq 10) { [void]$sb.Append('\n') }
        elseif ($code -eq 13) { [void]$sb.Append('\r') }
        elseif ($code -eq 9) { [void]$sb.Append('\t') }
        elseif ($code -lt 32) { [void]$sb.Append('\u' + $code.ToString('x4')) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Format-CustomJsonValue {
    param($Value, [int]$Level)
    $indent = ' ' * ($Level * 2)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [string]) { return (ConvertTo-CustomJsonString -Text $Value) }
    if ($Value -is [char]) { return (ConvertTo-CustomJsonString -Text ([string]$Value)) }
    if ($Value -is [byte] -or $Value -is [sbyte] -or $Value -is [int16] -or $Value -is [uint16] -or
        $Value -is [int] -or $Value -is [uint32] -or $Value -is [long] -or $Value -is [uint64]) {
        return ([System.IFormattable]$Value).ToString($null, $Invariant)
    }
    if ($Value -is [double] -or $Value -is [single]) {
        return ([double]$Value).ToString('R', $Invariant)
    }
    if ($Value -is [decimal]) { return $Value.ToString($Invariant) }
    if ($Value -is [datetime]) { return (ConvertTo-CustomJsonString -Text ($Value.ToString('o'))) }
    if ($Value -is [System.Collections.IDictionary]) {
        $keys = @($Value.Keys)
        if ($keys.Count -eq 0) { return '{}' }
        $parts = New-Object System.Collections.ArrayList
        foreach ($k in $keys) {
            [void]$parts.Add($indent + '  ' + (ConvertTo-CustomJsonString -Text ([string]$k)) + ': ' + (Format-CustomJsonValue -Value $Value[$k] -Level ($Level + 1)))
        }
        return "{`n" + ($parts -join ",`n") + "`n" + $indent + '}'
    }
    if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string])) {
        $items = New-Object System.Collections.ArrayList
        foreach ($item in $Value) { [void]$items.Add($item) }
        if ($items.Count -eq 0) { return '[]' }
        $parts = New-Object System.Collections.ArrayList
        foreach ($item in $items) {
            [void]$parts.Add($indent + '  ' + (Format-CustomJsonValue -Value $item -Level ($Level + 1)))
        }
        return "[`n" + ($parts -join ",`n") + "`n" + $indent + ']'
    }
    $props = @($Value.PSObject.Properties)
    if ($props.Count -eq 0) { return '{}' }
    $parts = New-Object System.Collections.ArrayList
    foreach ($p in $props) {
        [void]$parts.Add($indent + '  ' + (ConvertTo-CustomJsonString -Text $p.Name) + ': ' + (Format-CustomJsonValue -Value $p.Value -Level ($Level + 1)))
    }
    return "{`n" + ($parts -join ",`n") + "`n" + $indent + '}'
}

function ConvertTo-CustomJson {
    param($Data)
    return (Format-CustomJsonValue -Value $Data -Level 0) + "`n"
}

function Write-UrFileAtomicBytes {
    param([string]$Path, [byte[]]$Bytes)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $tmp = Join-Path $dir ('.' + (Split-Path -Leaf $Path) + '.tmp-' + [Guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllBytes($tmp, $Bytes)
        if (Test-Path -LiteralPath $Path) {
            try {
                [System.IO.File]::Replace($tmp, $Path, $null)
            } catch {
                [System.IO.File]::Copy($tmp, $Path, $true)
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        } else {
            [System.IO.File]::Move($tmp, $Path)
        }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function ConvertTo-CustomType {
    param([string]$Type)
    $t = ''
    if ($null -ne $Type) { $t = $Type.Trim().ToLowerInvariant() }
    if ($Types -notcontains $t) { throw ("不支持的类型: " + $Type + "（可选: " + ($Types -join ', ') + "）") }
    return $t
}

function ConvertTo-CustomValue {
    param([string]$Type, [string]$Value)
    $s = ''
    if ($null -ne $Value) { $s = $Value.Trim() }
    if ($Type -eq 'ip_cidr') {
        if (-not $s) { throw ("无效的 ip_cidr: '" + $Value + "'（不能为空）") }
        if ($s.Contains('%')) { throw ("无效的 ip_cidr: '" + $Value + "'") }
        $prefix = -1
        if ($s.IndexOf('/') -ge 0) {
            $parts = $s.Split('/')
            if ($parts.Count -ne 2) { throw ("无效的 ip_cidr: '" + $Value + "'") }
            $ipStr = $parts[0]
            $prefixStr = $parts[1]
            if ($prefixStr -notmatch '^[0-9]+$') { throw ("无效的 ip_cidr: '" + $Value + "'") }
            $parsedPrefix = 0
            if (-not [int]::TryParse($prefixStr, [ref]$parsedPrefix)) { throw ("无效的 ip_cidr: '" + $Value + "'") }
            $prefix = $parsedPrefix
        } else {
            $ipStr = $s
        }
        if (-not $ipStr.Contains(':')) {
            if ($ipStr -notmatch '^[0-9]{1,3}(\.[0-9]{1,3}){3}$') { throw ("无效的 ip_cidr: '" + $Value + "'") }
            if ($ipStr -match '(^|\.)0[0-9]') { throw ("无效的 ip_cidr: '" + $Value + "'") }
        }
        $addr = $null
        if (-not [System.Net.IPAddress]::TryParse($ipStr, [ref]$addr)) { throw ("无效的 ip_cidr: '" + $Value + "'") }
        if ($addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -and
            $addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
            throw ("无效的 ip_cidr: '" + $Value + "'")
        }
        $bytes = $addr.GetAddressBytes()
        $bits = $bytes.Length * 8
        if ($prefix -lt 0) { $prefix = $bits }
        if ($prefix -gt $bits) { throw ("无效的 ip_cidr: '" + $Value + "'") }
        $fullBytes = [int][Math]::Floor($prefix / 8)
        $rem = $prefix % 8
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            if ($i -lt $fullBytes) { continue }
            elseif ($i -eq $fullBytes -and $rem -gt 0) {
                $mask = (0xFF -shl (8 - $rem)) -band 0xFF
                $bytes[$i] = [byte]($bytes[$i] -band $mask)
            } else {
                $bytes[$i] = [byte]0
            }
        }
        if ($addr.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
            $ipText = (($bytes | ForEach-Object { [string]$_ }) -join '.')
            return $ipText + '/' + [string]$prefix
        }
        $netAddr = New-Object System.Net.IPAddress -ArgumentList (,$bytes)
        return $netAddr.ToString().ToLowerInvariant() + '/' + [string]$prefix
    }
    $s = $s.TrimEnd('.').ToLowerInvariant()
    if (-not $s) { throw ("无效的 " + $Type + " 值: '" + $Value + "'（不能为空）") }
    if ($s -match '\s') { throw ("无效的 " + $Type + " 值: '" + $Value + "'（不能包含空白）") }
    return $s
}

function Require-CustomType {
    param([string]$Type)
    try { return (ConvertTo-CustomType -Type $Type) } catch { Fail $_.Exception.Message }
}

function Require-CustomValue {
    param([string]$Type, [string]$Value)
    try { return (ConvertTo-CustomValue -Type $Type -Value $Value) } catch { Fail $_.Exception.Message }
}

function Get-CanonicalExisting {
    param([string]$Type, [string]$Value)
    try { return (ConvertTo-CustomValue -Type $Type -Value $Value) } catch { return ([string]$Value) }
}

function Read-CustomData {
    $existed = Test-Path -LiteralPath $DataPath
    if (-not $existed) {
        $newData = [pscustomobject][ordered]@{ version = 1; rules = @() }
        return @{ Data = $newData; Existed = $false; RawBytes = $null }
    }
    try {
        $raw = [System.IO.File]::ReadAllBytes($DataPath)
        $text = [System.Text.Encoding]::UTF8.GetString($raw)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $obj = ConvertFrom-Json -InputObject $text
    } catch {
        Fail ("读取 " + $DataPath + " 失败: " + $_.Exception.Message)
    }
    if ($null -eq $obj -or -not ($obj -is [pscustomobject])) {
        Fail ($DataPath + " 格式错误：顶层必须是 JSON 对象")
    }
    $rulesList = New-Object System.Collections.ArrayList
    $rulesProp = $obj.PSObject.Properties['rules']
    if ($null -ne $rulesProp -and $null -ne $rulesProp.Value) {
        $rv = $rulesProp.Value
        if ($rv -is [string] -or $rv -is [System.Collections.IDictionary] -or $rv -is [pscustomobject]) {
            Fail ($DataPath + " 格式错误：rules 必须是数组")
        }
        foreach ($r in @($rv)) {
            if ($null -eq $r -or -not ($r -is [pscustomobject])) {
                Fail ($DataPath + " 格式错误：rules 中的条目必须是对象")
            }
            [void]$rulesList.Add($r)
        }
    }
    $rulesArr = $rulesList.ToArray()
    if ($null -eq $rulesProp) {
        $obj | Add-Member -NotePropertyName rules -NotePropertyValue $rulesArr
    } else {
        $rulesProp.Value = $rulesArr
    }
    return @{ Data = $obj; Existed = $true; RawBytes = $raw }
}

function Get-CustomRules {
    param($Data)
    $list = New-Object System.Collections.ArrayList
    if ($null -ne $Data.PSObject.Properties['rules'] -and $null -ne $Data.rules) {
        foreach ($r in @($Data.rules)) {
            if ($null -ne $r) { [void]$list.Add($r) }
        }
    }
    return $list.ToArray()
}

function Get-PropValues {
    param($Prop)
    if ($null -eq $Prop -or $null -eq $Prop.Value) { return @() }
    return @($Prop.Value)
}

function Get-CustomEntries {
    param($Data, [string]$OnlyType = '')
    foreach ($rule in @(Get-CustomRules -Data $Data)) {
        foreach ($prop in @($rule.PSObject.Properties)) {
            $name = $prop.Name
            if ($Types -notcontains $name) { continue }
            if ($OnlyType -and $name -ne $OnlyType) { continue }
            foreach ($v in @(Get-PropValues -Prop $prop)) {
                [pscustomobject]@{ Type = $name; Value = [string]$v }
            }
        }
    }
}

function Restore-CustomDataFile {
    param([bool]$Existed, $RawBytes)
    if (-not $Existed) {
        if (Test-Path -LiteralPath $DataPath) { Remove-Item -LiteralPath $DataPath -Force -ErrorAction SilentlyContinue }
        return
    }
    Write-UrFileAtomicBytes -Path $DataPath -Bytes ([byte[]]$RawBytes)
}

function Save-CustomData {
    param($Data, [bool]$Existed, $RawBytes, [string]$SuccessMessage)
    $verProp = $Data.PSObject.Properties['version']
    if ($null -eq $verProp) {
        $Data | Add-Member -NotePropertyName version -NotePropertyValue 1
    } else {
        $verProp.Value = 1
    }
    $json = ConvertTo-CustomJson -Data $Data
    $enc = New-Object System.Text.UTF8Encoding -ArgumentList $false
    $bytes = $enc.GetBytes($json)
    try {
        Write-UrFileAtomicBytes -Path $DataPath -Bytes $bytes
    } catch {
        Fail ("写入 " + $DataPath + " 失败: " + $_.Exception.Message)
    }

    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        Write-Output $SuccessMessage
        Write-Output ("未找到 " + $ConfigPath + "，跳过 sing-box check 与重启")
        return
    }
    $singBox = Find-UrSingBox -BaseDir $BaseDir
    $chk = Invoke-ProcessCapture -FilePath $singBox -Arguments @('check', '-c', $ConfigPath) -TimeoutSeconds 60
    if ($chk.TimedOut -or $chk.ExitCode -ne 0) {
        try { Restore-CustomDataFile -Existed $Existed -RawBytes $RawBytes } catch { }
        $msg = (([string]$chk.StdErr + ' ' + [string]$chk.StdOut).Trim())
        if (-not $msg) {
            if ($chk.TimedOut) { $msg = 'timeout' } else { $msg = 'exit code ' + $chk.ExitCode }
        }
        if ($msg.Length -gt 400) { $msg = $msg.Substring(0, 400) }
        Fail ("sing-box check 失败：" + $msg + "`n已恢复原 custom-cn.json")
    }
    Write-Output $SuccessMessage
    $rr = $null
    try {
        $rr = Restart-UrLocalSingBox -BaseDir $BaseDir -SingBox $singBox
    } catch {
        $err = $_.Exception.Message
        Fail ("配置已保存（custom-cn.json 为新内容），但重启本机 sing-box 失败：" + $err + "`n请在管理员 PowerShell 执行 urproxy off 再 urproxy on")
    }
    $rrOk = $false
    if ($null -ne $rr) { $rrOk = [bool](Get-UrValue -Object $rr -Key 'Ok') }
    if (-not $rrOk) {
        $err = ''
        if ($null -ne $rr) { $err = [string](Get-UrValue -Object $rr -Key 'Error') }
        if (-not $err) { $err = '未知错误' }
        Fail ("配置已保存（custom-cn.json 为新内容），但重启本机 sing-box 失败：" + $err + "`n请在管理员 PowerShell 执行 urproxy off 再 urproxy on")
    }
    $wasRunning = $false
    if ($null -ne $rr -and $null -ne (Get-UrValue -Object $rr -Key 'WasRunning')) {
        $wasRunning = [bool](Get-UrValue -Object $rr -Key 'WasRunning')
    }
    if ($wasRunning) {
        Write-Output '已通过 sing-box check，并已重启本机 sing-box'
    } else {
        Write-Output '已通过 sing-box check（本机 sing-box 未在运行，跳过重启）'
    }
}

$argv = @()
foreach ($a in $args) { $argv += [string]$a }
if ($argv.Count -eq 0) { Show-CustomUsage; exit 2 }
$first = [string]$argv[0]
if ($first -in @('-h', '--help', '-Help', '/?', 'help')) { Show-CustomUsage; exit 0 }
$cmd = $first.ToLowerInvariant()
$rest = @()
if ($argv.Count -gt 1) { $rest = @($argv[1..($argv.Count - 1)]) }

if ($cmd -eq 'list') {
    $typeFilter = $null
    for ($i = 0; $i -lt $rest.Count; $i++) {
        $a = [string]$rest[$i]
        $al = $a.ToLowerInvariant()
        if ($al -eq '-type' -or $al -eq '--type') {
            if ($i + 1 -ge $rest.Count) { Fail '缺少 TYPE 参数' 2 }
            $typeFilter = [string]$rest[$i + 1]
            $i++
        } elseif ($al -like '-type=*' -or $al -like '--type=*') {
            $typeFilter = $a.Substring($a.IndexOf('=') + 1)
        } else {
            Fail ("未知参数: " + $a) 2
        }
    }
    if ($typeFilter) { $typeFilter = Require-CustomType -Type $typeFilter }
    $state = Read-CustomData
    $entries = @(Get-CustomEntries -Data $state.Data -OnlyType $typeFilter)
    if ($entries.Count -eq 0) {
        if ($typeFilter) {
            Write-Output ("custom-cn 中没有 " + $typeFilter + " 类型的条目")
        } else {
            Write-Output 'custom-cn 为空'
        }
        exit 0
    }
    for ($i = 0; $i -lt $entries.Count; $i++) {
        Write-Output ("{0}. {1}: {2}" -f ($i + 1), $entries[$i].Type, $entries[$i].Value)
    }
    exit 0
}
elseif ($cmd -eq 'find') {
    if ($rest.Count -ne 1) { Fail '用法: custom-cn.ps1 find <value>' 2 }
    $query = ([string]$rest[0]).Trim()
    if (-not $query) { Fail '查询值不能为空' }
    $needle = $query.ToLowerInvariant()
    $state = Read-CustomData
    $found = $false
    foreach ($e in @(Get-CustomEntries -Data $state.Data)) {
        if ($e.Value.ToLowerInvariant().Contains($needle)) {
            Write-Output ("{0}: {1}" -f $e.Type, $e.Value)
            $found = $true
        }
    }
    if (-not $found) { Write-Output ('未找到包含 "' + $query + '" 的条目') }
    exit 0
}
elseif ($cmd -eq 'test') {
    if ($rest.Count -ne 1) { Fail '用法: custom-cn.ps1 test <domain|ip>' 2 }
    $target = ([string]$rest[0]).Trim()
    if (-not $target) { Fail '测试目标不能为空' }
    if (-not (Test-Path -LiteralPath $DataPath)) { Fail ("规则集文件不存在: " + $DataPath) }
    $singBox = Find-UrSingBox -BaseDir $BaseDir
    $r = Invoke-ProcessCapture -FilePath $singBox -Arguments @('rule-set', 'match', '-f', 'source', $DataPath, $target) -TimeoutSeconds 30
    if ($r.TimedOut -or $r.ExitCode -ne 0) {
        $msg = (([string]$r.StdErr + ' ' + [string]$r.StdOut).Trim())
        if (-not $msg) { if ($r.TimedOut) { $msg = 'timeout' } else { $msg = 'exit code ' + $r.ExitCode } }
        if ($msg.Length -gt 400) { $msg = $msg.Substring(0, 400) }
        Fail ("sing-box rule-set match 失败：" + $msg)
    }
    # sing-box 的 match 结果可能写到 stderr（1.14 实测），两者合并判断（exit 0 时非空即命中）
    if ((([string]$r.StdOut) + ([string]$r.StdErr)).Trim().Length -gt 0) {
        Write-Output ("命中: " + $target)
        exit 0
    }
    Write-Output ("未命中: " + $target)
    exit 1
}
elseif ($cmd -eq 'add') {
    if ($rest.Count -ne 2) { Fail '用法: custom-cn.ps1 add <type> <value>' 2 }
    $type = Require-CustomType -Type ([string]$rest[0])
    $value = Require-CustomValue -Type $type -Value ([string]$rest[1])
    $state = Read-CustomData
    $data = $state.Data
    $rules = @(Get-CustomRules -Data $data)
    foreach ($rule in $rules) {
        $prop = $rule.PSObject.Properties[$type]
        if ($null -eq $prop) { continue }
        foreach ($v in @(Get-PropValues -Prop $prop)) {
            if ((Get-CanonicalExisting -Type $type -Value ([string]$v)) -eq $value) {
                Write-Output ("已存在: " + $type + " " + $value + "（未修改）")
                exit 0
            }
        }
    }
    $targetRule = $null
    foreach ($rule in $rules) {
        if ($null -ne $rule.PSObject.Properties[$type]) { $targetRule = $rule; break }
    }
    if ($null -ne $targetRule) {
        $prop = $targetRule.PSObject.Properties[$type]
        $cur = @(Get-PropValues -Prop $prop)
        $prop.Value = @($cur) + @($value)
    } else {
        $newRule = New-Object psobject
        $newRule | Add-Member -NotePropertyName $type -NotePropertyValue @($value)
        $rules = @($rules) + @($newRule)
        $data.rules = $rules
    }
    Save-CustomData -Data $data -Existed $state.Existed -RawBytes $state.RawBytes -SuccessMessage ("已添加: " + $type + " " + $value)
    exit 0
}
elseif ($cmd -eq 'edit' -or $cmd -eq 'modify') {
    if ($rest.Count -ne 3) { Fail '用法: custom-cn.ps1 edit <type> <old> <new>' 2 }
    $type = Require-CustomType -Type ([string]$rest[0])
    $oldArg = [string]$rest[1]
    $newArg = [string]$rest[2]
    $oldVal = Require-CustomValue -Type $type -Value $oldArg
    $newVal = Require-CustomValue -Type $type -Value $newArg
    $state = Read-CustomData
    $data = $state.Data
    $rules = @(Get-CustomRules -Data $data)
    $foundProp = $null
    $foundIdx = -1
    foreach ($rule in $rules) {
        $prop = $rule.PSObject.Properties[$type]
        if ($null -eq $prop) { continue }
        $vals = @(Get-PropValues -Prop $prop)
        for ($i = 0; $i -lt $vals.Count; $i++) {
            if ((Get-CanonicalExisting -Type $type -Value ([string]$vals[$i])) -eq $oldVal) {
                $foundProp = $prop
                $foundIdx = $i
                break
            }
        }
        if ($null -ne $foundProp) { break }
    }
    if ($null -eq $foundProp) { Fail ("未找到: " + $type + " " + $oldArg) }
    if ($newVal -eq $oldVal) {
        Write-Output ("no-op: " + $type + " " + $oldVal + "（值未变化）")
        exit 0
    }
    foreach ($rule in $rules) {
        $prop = $rule.PSObject.Properties[$type]
        if ($null -eq $prop) { continue }
        foreach ($v in @(Get-PropValues -Prop $prop)) {
            if ((Get-CanonicalExisting -Type $type -Value ([string]$v)) -eq $newVal) {
                Fail ("已存在: " + $type + " " + $newVal + "（未修改）")
            }
        }
    }
    $vals = @(Get-PropValues -Prop $foundProp)
    $vals[$foundIdx] = $newVal
    $foundProp.Value = $vals
    Save-CustomData -Data $data -Existed $state.Existed -RawBytes $state.RawBytes -SuccessMessage ("已修改: " + $type + " " + $oldVal + " -> " + $newVal)
    exit 0
}
elseif ($cmd -eq 'delete' -or $cmd -eq 'rm' -or $cmd -eq 'remove') {
    if ($rest.Count -ne 2) { Fail '用法: custom-cn.ps1 delete <type> <value>' 2 }
    $type = Require-CustomType -Type ([string]$rest[0])
    $value = Require-CustomValue -Type $type -Value ([string]$rest[1])
    $state = Read-CustomData
    if (-not $state.Existed) { Fail ("未找到: " + $type + " " + $value) }
    $data = $state.Data
    $rules = @(Get-CustomRules -Data $data)
    $removed = 0
    foreach ($rule in $rules) {
        $prop = $rule.PSObject.Properties[$type]
        if ($null -eq $prop) { continue }
        $vals = @(Get-PropValues -Prop $prop)
        $kept = New-Object System.Collections.ArrayList
        foreach ($v in $vals) {
            if ((Get-CanonicalExisting -Type $type -Value ([string]$v)) -eq $value) {
                $removed++
            } else {
                [void]$kept.Add($v)
            }
        }
        if ($kept.Count -ne $vals.Count) { $prop.Value = $kept.ToArray() }
    }
    if ($removed -eq 0) { Fail ("未找到: " + $type + " " + $value) }
    $cleaned = New-Object System.Collections.ArrayList
    foreach ($rule in $rules) {
        foreach ($p in @($rule.PSObject.Properties)) {
            if ($Types -contains $p.Name) {
                $vals = @(Get-PropValues -Prop $p)
                if ($vals.Count -eq 0) { $rule.PSObject.Properties.Remove($p.Name) }
            }
        }
        if (@($rule.PSObject.Properties).Count -gt 0) { [void]$cleaned.Add($rule) }
    }
    $data.rules = $cleaned.ToArray()
    Save-CustomData -Data $data -Existed $state.Existed -RawBytes $state.RawBytes -SuccessMessage ("已删除: " + $type + " " + $value)
    exit 0
}
else {
    Fail ("未知命令: " + $first) 2
}
