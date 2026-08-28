<#
.SYNOPSIS
    安装 Codex 安全启动器：一个全局命令 + 一个桌面快捷方式。

.DESCRIPTION
    launch-codex.ps1 的路径太长，不适合每次手敲。本脚本：

      1. 在 %LOCALAPPDATA%\Microsoft\WindowsApps\ 放一个 codex-start.cmd
         该目录默认在用户 PATH 上，所以任意位置敲 `codex-start` 就能启动
      2. 在桌面创建快捷方式（使用应用自带图标，最小化窗口运行）

    >> 为什么 .cmd 必须是纯 ASCII <<

    cmd.exe 按系统 OEM 代码页（简中为 936）读 .cmd。
    文件里如果有 UTF-8 编码的中文（即使只在 REM 注释里），
    被按 936 解析后可能产生破坏语法的字节，实测会报「系统找不到指定的路径。」
    因此本脚本写出的 .cmd 只用 ASCII。

    这与仓库里 .ps1 必须带 BOM 是两个相反的坑：
      * PowerShell 5.1 对无 BOM 的 UTF-8 .ps1 按 GBK 解析 -> 要加 BOM
      * cmd.exe 压根不读 UTF-8                          -> 要避免非 ASCII

.EXAMPLE
    .\install-launcher.ps1
    .\install-launcher.ps1 -Uninstall
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch] $Uninstall,
    [string] $ShortcutName = 'Codex (safe launch)'
)

$cmdDir  = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
$cmdPath = Join-Path $cmdDir 'codex-start.cmd'
$lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) ($ShortcutName + '.lnk')

if ($Uninstall) {
    foreach ($p in @($cmdPath, $lnkPath)) {
        if (Test-Path -LiteralPath $p) {
            Remove-Item -LiteralPath $p -Force
            Write-Host ('已删除 ' + $p)
        }
    }
    return
}

$target = Join-Path $PSScriptRoot 'launch-codex.ps1'
if (-not (Test-Path -LiteralPath $target)) { throw "找不到 launch-codex.ps1: $target" }
if (-not (Test-Path -LiteralPath $cmdDir))  { throw "目录不存在: $cmdDir" }

# ---- 1. 全局命令 ----
# 刻意只用 ASCII，原因见上方 .DESCRIPTION
$body = @(
    '@echo off',
    'REM Codex launcher - rebuilds the node runtime cache when an app update',
    "REM invalidates it (Windows Home has no EFS, so the app's own copy path hangs).",
    'REM See https://github.com/Haohaha-11/codex-debug',
    ('powershell -NoProfile -ExecutionPolicy Bypass -File "{0}" %*' -f $target)
) -join "`r`n"

if ($PSCmdlet.ShouldProcess($cmdPath, '写入启动器命令')) {
    [IO.File]::WriteAllText($cmdPath, $body + "`r`n", [Text.Encoding]::ASCII)
    Write-Host ('已写入: ' + $cmdPath)
    Write-Host '  -> 以后在任意目录敲  codex-start  即可'
}

# ---- 2. 桌面快捷方式 ----
if ($PSCmdlet.ShouldProcess($lnkPath, '创建桌面快捷方式')) {
    $ws  = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($lnkPath)
    $lnk.TargetPath       = $cmdPath
    $lnk.WorkingDirectory = $env:USERPROFILE
    $lnk.Description      = 'Launch Codex, rebuilding the runtime cache first if an update invalidated it'
    $lnk.WindowStyle      = 7          # 最小化运行：缓存命中时几乎看不到窗口
    $pkg = Get-AppxPackage OpenAI.Codex -EA SilentlyContinue | Select-Object -First 1
    if ($pkg) {
        $ico = Join-Path $pkg.InstallLocation 'app\resources\icon-chatgpt.ico'
        if (Test-Path -LiteralPath $ico) { $lnk.IconLocation = $ico }
    }
    $lnk.Save()
    Write-Host ('已创建: ' + $lnkPath)
}

Write-Host ''
Write-Host '安装完成。以后请用这个启动，不要用开始菜单里的原图标 ——'
Write-Host '只有它会在应用升级导致缓存失效时自动重建。'
