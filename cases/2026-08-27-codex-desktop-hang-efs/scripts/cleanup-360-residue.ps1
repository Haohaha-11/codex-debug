<#
.SYNOPSIS
    清理安全软件卸载后的残留：孤儿服务键、.sys 驱动文件、COM/shell 扩展、目录。

.DESCRIPTION
    官方卸载程序常常留下：
      * 孤儿服务/驱动注册键
      * system32\drivers 下的 .sys 文件
      * 指向已删除 DLL 的 COM CLSID 注册项（会拖慢资源管理器右键菜单）
      * shell 扩展与图标覆盖处理器
      * ProgramData / Program Files 下的空壳目录

    >> 运行前提 <<
    必须先确认该软件的进程与驱动**都已停止**（重启之后）。
    脚本内置了安全闸：检测到相关进程仍在运行会直接中止。

    >> 性能提示 <<
    不要用 HKLM:\SOFTWARE\Classes\*\shellex\... 这类通配符路径去做全注册表扫描，
    它会遍历上万个文件类型键，可能跑几十分钟。本脚本只针对已知位置。
    （注意：Classes 下确实存在一个名为 "*" 的真实键，所以要用 -LiteralPath 访问它。）

.EXAMPLE
    .\cleanup-360-residue.ps1 -WhatIf
    .\cleanup-360-residue.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]   $ProcPattern = '360|zhudong|safesvr|qihoo',
    [string]   $KeyPattern  = '^(360|Q360)|ZhuDongFangYu',
    [string]   $DllPattern  = '\\360\\|360Safe\\|360sd\\|360UDiskGuard|SoftMgrExt',
    [string[]] $Directories = @(
        (Join-Path ${env:ProgramFiles(x86)} '360'),
        (Join-Path $env:ProgramFiles        '360'),
        (Join-Path $env:ProgramData         '360Safe'),
        (Join-Path $env:ProgramData         '360sd'),
        (Join-Path $env:LOCALAPPDATA        '360Safe')
    )
)

$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw '需要管理员权限。' }

# ---------- 安全闸 ----------
$alive = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $ProcPattern }
if ($alive) {
    throw ("中止：相关进程仍在运行 -> {0}。请先禁用服务并重启。" -f (($alive.ProcessName | Select-Object -Unique) -join ', '))
}
Write-Host '安全闸通过：无相关进程运行' -ForegroundColor Green

$svcRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services'
$drvDir  = Join-Path $env:SystemRoot 'System32\drivers'

# ---------- 1. 孤儿服务/驱动键 ----------
Write-Host "`n=== 服务 / 驱动注册键 ===" -ForegroundColor Cyan
Get-ChildItem $svcRoot -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -match $KeyPattern } |
    ForEach-Object {
        if ($PSCmdlet.ShouldProcess($_.PSChildName, '删除服务键')) {
            try { Remove-Item -LiteralPath $_.PSPath -Recurse -Force -ErrorAction Stop; Write-Host ("  [已删除] " + $_.PSChildName) }
            catch { Write-Host ("  [失败  ] {0}: {1}" -f $_.PSChildName, $_.Exception.Message.Split("`n")[0]) -ForegroundColor Red }
        }
    }

# ---------- 2. .sys 驱动文件 ----------
Write-Host "`n=== 驱动文件 ===" -ForegroundColor Cyan
Get-ChildItem $drvDir -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^360|^qihoo' } |
    ForEach-Object {
        if ($PSCmdlet.ShouldProcess($_.Name, '删除驱动文件')) {
            try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; Write-Host ("  [已删除] " + $_.Name) }
            catch { Write-Host ("  [失败  ] " + $_.Name) -ForegroundColor Red }
        }
    }

# ---------- 3. COM / shell 扩展 ----------
Write-Host "`n=== COM 注册项 ===" -ForegroundColor Cyan
$approved = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Approved'
$guids = @()
foreach ($root in @('HKLM:\SOFTWARE\Classes\CLSID', 'HKLM:\SOFTWARE\Classes\WOW6432Node\CLSID')) {
    Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
        $ip = Join-Path $_.PSPath 'InprocServer32'
        if (-not (Test-Path $ip)) { return }
        $dll = (Get-ItemProperty $ip -ErrorAction SilentlyContinue).'(default)'
        if ($dll -and $dll -match $DllPattern) {
            $guids += $_.PSChildName
            if ($PSCmdlet.ShouldProcess($_.PSChildName, '删除 CLSID')) {
                Remove-Item -LiteralPath $_.PSPath -Recurse -Force -ErrorAction SilentlyContinue
                if (Test-Path $approved) { Remove-ItemProperty -LiteralPath $approved -Name $_.PSChildName -ErrorAction SilentlyContinue }
            }
        }
    }
}
Write-Host ("  已移除 {0} 个 CLSID 注册项" -f $guids.Count)

# 只查已知的处理器位置。注意 '*' 是 Classes 下的真实键名，必须用 -LiteralPath。
Write-Host "`n=== shell 处理器 ===" -ForegroundColor Cyan
$handlerRoots = @(
    'HKLM:\SOFTWARE\Classes\*\shellex\ContextMenuHandlers',
    'HKLM:\SOFTWARE\Classes\Directory\shellex\ContextMenuHandlers',
    'HKLM:\SOFTWARE\Classes\Directory\Background\shellex\ContextMenuHandlers',
    'HKLM:\SOFTWARE\Classes\Drive\shellex\ContextMenuHandlers',
    'HKLM:\SOFTWARE\Classes\Folder\shellex\ContextMenuHandlers',
    'HKLM:\SOFTWARE\Classes\AllFilesystemObjects\shellex\ContextMenuHandlers',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\ShellIconOverlayIdentifiers'
)
foreach ($hr in $handlerRoots) {
    if (-not (Test-Path -LiteralPath $hr)) { continue }
    Get-ChildItem -LiteralPath $hr -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '360' } |
        ForEach-Object {
            if ($PSCmdlet.ShouldProcess($_.PSChildName, '删除处理器')) {
                Remove-Item -LiteralPath $_.PSPath -Recurse -Force -ErrorAction SilentlyContinue
                Write-Host ("  [已删除] " + $_.PSChildName)
            }
        }
}

# ---------- 4. 目录（可能有 shell 扩展 DLL 被 explorer 占用）----------
Write-Host "`n=== 目录 ===" -ForegroundColor Cyan
foreach ($d in $Directories) {
    if (-not (Test-Path -LiteralPath $d)) { continue }
    if (-not $PSCmdlet.ShouldProcess($d, '删除目录')) { continue }
    try {
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction Stop
        Write-Host ("  [已删除] " + $d)
    } catch {
        # shell 扩展 DLL 被 explorer.exe 加载 -> 重启 explorer 释放句柄
        Write-Host ("  [被占用] {0} —— 重启 explorer 后重试" -f $d) -ForegroundColor Yellow
        Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 5      # Windows 的 AutoRestartShell 会自动拉起
        try { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction Stop; Write-Host ("  [已删除] " + $d) }
        catch {
            Write-Host ("  [仍失败] {0} —— 已排入下次开机删除队列" -f $d) -ForegroundColor Yellow
            $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
            $cur = @((Get-ItemProperty -LiteralPath $k -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations) | Where-Object { $_ }
            Set-ItemProperty -LiteralPath $k -Name PendingFileRenameOperations -Value ($cur + @("\??\$d", '')) -Type MultiString
        }
    }
}

# ---------- 5. 复核 ----------
Write-Host "`n=== 复核 ===" -ForegroundColor Cyan
Write-Host ("  服务键   : {0}" -f @(Get-ChildItem $svcRoot -EA SilentlyContinue | ? { $_.PSChildName -match $KeyPattern }).Count)
Write-Host ("  驱动文件 : {0}" -f @(Get-ChildItem $drvDir -File -EA SilentlyContinue | ? { $_.Name -match '^360' }).Count)
Write-Host ("  进程     : {0}" -f @(Get-Process -EA SilentlyContinue | ? { $_.ProcessName -match $ProcPattern }).Count)
foreach ($d in $Directories) { if (Test-Path -LiteralPath $d) { Write-Host ("  残留目录 : " + $d) -ForegroundColor Yellow } }
