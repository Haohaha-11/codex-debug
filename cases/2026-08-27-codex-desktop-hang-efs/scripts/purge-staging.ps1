<#
.SYNOPSIS
    清理 Codex 桌面版残留的 .staging-* 解压目录。

.DESCRIPTION
    应用启动时会把内置 Node 运行时解压到:
        %LOCALAPPDATA%\OpenAI\Codex\runtimes\cua_node\.staging-<hash>-<rand>\
    完成后再 rename 成最终目录。

    如果解压过程被中断（用户等不及杀掉了进程），staging 目录就会遗留下来。
    每次启动失败累积一个 —— 本案例中累积了 72 个。

    清理它们不会丢失任何数据：已完成的运行时在 <hash> 目录里，不在 .staging-* 里。

.NOTES
    清理后首次启动仍可能耗时数分钟（需要完整解压一次约 200MB / 4600 个文件）。
    **不要中途杀进程**，否则又会留下新的残留。
    完成后运行时被缓存，之后启动即为秒开。

.EXAMPLE
    .\purge-staging.ps1 -WhatIf      # 先看看会删什么
    .\purge-staging.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\runtimes\cua_node')
)

if (-not (Test-Path -LiteralPath $RuntimeRoot)) {
    Write-Host "运行时目录不存在: $RuntimeRoot"
    return
}

# 先确认应用没在跑 —— 否则删到一半它又建新的
$running = Get-Process ChatGPT -ErrorAction SilentlyContinue
if ($running) {
    Write-Host ("检测到 {0} 个 ChatGPT 进程仍在运行。" -f $running.Count) -ForegroundColor Yellow
    if ($PSCmdlet.ShouldProcess('ChatGPT', '结束进程')) {
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        Write-Host '  已结束。'
    }
}

$staging = @(Get-ChildItem -LiteralPath $RuntimeRoot -Directory -Force -Filter '.staging-*' -ErrorAction SilentlyContinue)
Write-Host ("发现 {0} 个残留 staging 目录" -f $staging.Count)

if (-not $staging.Count) { Write-Host '无需清理。' -ForegroundColor Green; return }

$purged = 0
foreach ($s in $staging) {
    if (-not $PSCmdlet.ShouldProcess($s.FullName, '删除')) { continue }
    try {
        Remove-Item -LiteralPath $s.FullName -Recurse -Force -ErrorAction Stop
        $purged++
    } catch {
        # 深层路径或加密文件可能删不掉，用 robocopy 镜像空目录的办法强制清空
        $empty = Join-Path $env:TEMP ("empty_{0}" -f $PID)
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        & robocopy.exe $empty $s.FullName /MIR /NFL /NDL /NJH /NJS /NC /NS 2>&1 | Out-Null
        Remove-Item -LiteralPath $s.FullName -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $empty -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $s.FullName)) { $purged++ }
    }
}

$left = @(Get-ChildItem -LiteralPath $RuntimeRoot -Directory -Force -Filter '.staging-*' -ErrorAction SilentlyContinue).Count
Write-Host ("已清理 {0} 个，剩余 {1} 个" -f $purged, $left) -ForegroundColor $(if ($left) { 'Yellow' } else { 'Green' })

# 顺带报告一下缓存好的运行时是否完整
Get-ChildItem -LiteralPath $RuntimeRoot -Directory -Force -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notlike '.staging-*' } |
    ForEach-Object {
        $nm = Join-Path $_.FullName 'bin\node_modules'
        $ok = Test-Path -LiteralPath $nm
        $cnt = if ($ok) { @(Get-ChildItem -LiteralPath $nm -Recurse -File -Force -ErrorAction SilentlyContinue).Count } else { 0 }
        Write-Host ("  缓存运行时 {0}: bin\node_modules={1} 文件数={2}" -f $_.Name, $ok, $cnt)
    }
