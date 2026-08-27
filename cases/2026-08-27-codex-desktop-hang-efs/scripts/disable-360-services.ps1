<#
.SYNOPSIS
    禁用（而非删除）某个安全软件的全部服务与内核驱动，并备份原始配置。

.DESCRIPTION
    很多安全软件带「自我保护」：其内核驱动会拦截对自身进程与文件的操作，
    导致官方卸载程序都无法启动（表现为 Access is denied，且进程路径不可读）。

    正确的处理顺序：
        1. 把全部相关服务/驱动的 Start 改为 4（禁用）—— 本脚本
        2. 重启，驱动不再加载，自我保护失效
        3. 运行**官方卸载程序**，让它正确反注册驱动
        4. 再清理残留（见 cleanup-360-residue.ps1）

    >> 关键安全说明 <<
    本脚本只改 Start 值，不删除任何文件。
    绝对不要跳过第 2~3 步直接删除 .sys 文件：
    保留一个 Start=0(Boot) 或 Start=1(System) 的驱动注册键而文件已不存在，
    是把 Windows 搞到无法引导的经典方式。

    原始 Start 值会写入 JSON 备份，可随时还原。

.PARAMETER Pattern
    匹配服务名 / ImagePath / DisplayName 的正则。默认针对 360安全卫士。

.EXAMPLE
    .\disable-360-services.ps1                       # 需要管理员权限
    .\disable-360-services.ps1 -Restore backup.json  # 还原
#>
[CmdletBinding()]
param(
    [string] $NamePattern  = '^(360|Q360)|ZhuDongFangYu',
    [string] $PathPattern  = '360safe|360sd|\\360\\|qihoo|ZhuDongFangYu|safesvr',
    [string] $BackupPath   = (Join-Path $env:TEMP 'security-services-backup.json'),
    [string] $Restore
)

$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw '需要管理员权限。请以管理员身份重新运行。' }

$svcRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services'

# ---------- 还原模式 ----------
if ($Restore) {
    $items = Get-Content -LiteralPath $Restore -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($i in $items) {
        $k = Join-Path $svcRoot $i.Name
        if (Test-Path -LiteralPath $k) {
            Set-ItemProperty -LiteralPath $k -Name Start -Value $i.Start -Type DWord -ErrorAction SilentlyContinue
            Write-Host ("  已还原 {0} -> Start={1}" -f $i.Name, $i.Start)
        } else {
            Write-Host ("  跳过 {0}（服务键已不存在）" -f $i.Name)
        }
    }
    Write-Host '还原完成，重启后生效。' -ForegroundColor Green
    return
}

# ---------- 1. 发现目标 ----------
$targets = @()
Get-ChildItem $svcRoot -ErrorAction SilentlyContinue | ForEach-Object {
    $name = $_.PSChildName
    $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
    if (-not $p) { return }
    if ($name -match $NamePattern -or
        [string]$p.ImagePath   -match $PathPattern -or
        [string]$p.DisplayName -match $PathPattern) {
        $targets += [pscustomobject]@{
            Name      = $name
            Start     = $p.Start
            ImagePath = [string]$p.ImagePath
            Display   = [string]$p.DisplayName
        }
    }
}

Write-Host ("发现 {0} 个目标服务/驱动:" -f $targets.Count) -ForegroundColor Cyan
$targets | ForEach-Object { Write-Host ("  {0,-24} Start={1}" -f $_.Name, $_.Start) }
if (-not $targets.Count) { return }

# ---------- 2. 备份（务必在修改之前）----------
$targets | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $BackupPath -Encoding UTF8
Write-Host ("`n原始配置已备份 -> {0}" -f $BackupPath) -ForegroundColor Green
Write-Host  '  还原命令:  .\disable-360-services.ps1 -Restore "<备份文件>"'

# ---------- 3. 禁用 ----------
Write-Host "`n正在禁用…" -ForegroundColor Cyan
$ok = 0; $fail = 0
foreach ($t in $targets) {
    $k = Join-Path $svcRoot $t.Name
    try {
        Set-ItemProperty -LiteralPath $k -Name Start -Value 4 -Type DWord -ErrorAction Stop
        # 复核 —— 自我保护有可能把值改回去
        if ((Get-ItemProperty -LiteralPath $k -ErrorAction Stop).Start -eq 4) {
            Write-Host ("  [OK]       {0}" -f $t.Name); $ok++
        } else {
            Write-Host ("  [被改回]   {0}  <- 自我保护正在还原该值" -f $t.Name) -ForegroundColor Yellow; $fail++
        }
    } catch {
        Write-Host ("  [被拦截]   {0}: {1}" -f $t.Name, $_.Exception.Message.Split("`n")[0]) -ForegroundColor Red
        $fail++
    }
}

Write-Host ''
if ($fail -eq 0) {
    Write-Host "全部 $ok 个已禁用。" -ForegroundColor Green
    Write-Host '下一步: 重启电脑 -> 运行官方卸载程序 -> 清理残留。'
} else {
    Write-Host "成功 $ok / 失败 $fail。" -ForegroundColor Yellow
    Write-Host '部分项被自我保护拦截，需改用安全模式：驱动在安全模式下不会加载。'
}
