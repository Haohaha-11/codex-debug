<#
.SYNOPSIS
    绕过 CopyFileW，直接预建 Codex 的运行时缓存目录。

.DESCRIPTION
    当 MSIX 包内的文件带 NTFS EFS `Encrypted` 属性、而当前账户又没有 EFS 证书时，
    应用启动时的 copyFileSync -> CopyFileW 会全部失败（Win32 6000），
    应用改走同步兜底 writeFileSync(readFileSync(src))，
    在 Electron 主线程上逐个文件执行，实测约 2.6 文件/秒 —— 4663 个文件要跑近 30 分钟，
    期间窗口不显示、界面完全无响应。

    本脚本做同样的事，但：
      * 不调用 CopyFileW，因此没有那次注定失败的系统调用
      * 没有 V8 抛异常 / catch 的开销
      * 不在应用的 UI 线程上
    实测 4680 个文件 / 318.9 MB 用时 66 秒，目标文件不带 Encrypted 属性。

    跑完后应用启动直接命中缓存，秒开。

.NOTES
    >> 什么时候需要再跑一次 <<
    缓存目录名是**版本相关的哈希**。应用每次升级 -> 哈希变化 -> 缓存失效 -> 卡死复现。
    所以每次 Codex 升级后如果又打不开，重跑本脚本即可。

    哈希值从残留的 staging 目录名里读：
        %LOCALAPPDATA%\OpenAI\Codex\runtimes\cua_node\.staging-<哈希>-<随机>
    脚本会自动识别，通常不需要手工指定。

.PARAMETER Hash
    目标缓存目录名。省略时自动从 .staging-* 目录名推断。

.EXAMPLE
    .\prebuild-runtime-cache.ps1
    .\prebuild-runtime-cache.ps1 -Hash 759ccb73c5d75f83
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $PackageName = 'OpenAI.Codex',
    [string] $Hash,
    [string] $RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\runtimes\cua_node')
)

$ErrorActionPreference = 'Stop'

# ---- 1. 定位当前已安装包内的运行时源目录 ----
$pkg = Get-AppxPackage $PackageName | Select-Object -First 1
if (-not $pkg) { throw "未找到已安装的包: $PackageName" }
$src = Join-Path $pkg.InstallLocation 'app\resources\cua_node'
if (-not (Test-Path -LiteralPath $src)) { throw "未找到运行时源目录: $src" }
Write-Host ("包版本 : {0}" -f $pkg.Version)
Write-Host ("源目录 : {0}" -f $src)

# ---- 2. 推断目标缓存哈希 ----
if (-not $Hash) {
    $stg = @(Get-ChildItem -LiteralPath $RuntimeRoot -Directory -Force -Filter '.staging-*' -EA SilentlyContinue)
    if (-not $stg.Count) {
        throw '没有 .staging-* 目录可供推断哈希。请先启动一次应用（让它开始解压），再运行本脚本；或用 -Hash 手工指定。'
    }
    # .staging-<hash>-<rand>
    $Hash = ($stg[0].Name -split '-')[1]
}
$dst = Join-Path $RuntimeRoot $Hash
Write-Host ("目标   : {0}" -f $dst)

if (-not $PSCmdlet.ShouldProcess($dst, '预建运行时缓存')) { return }

# ---- 3. 停止应用，避免与它争抢 ----
$p = Get-Process ChatGPT -EA SilentlyContinue
if ($p) {
    Write-Host ("结束 {0} 个 ChatGPT 进程…" -f $p.Count)
    $p | Stop-Process -Force -EA SilentlyContinue
    Start-Sleep -Seconds 3
}

# ---- 4. 清理 staging 残留 ----
$stg = @(Get-ChildItem -LiteralPath $RuntimeRoot -Directory -Force -Filter '.staging-*' -EA SilentlyContinue)
if ($stg.Count) {
    Write-Host ("清理 {0} 个 staging 残留…" -f $stg.Count)
    foreach ($s in $stg) { Remove-Item -LiteralPath $s.FullName -Recurse -Force -EA SilentlyContinue }
}

if (Test-Path -LiteralPath $dst) {
    Write-Host '目标已存在，先删除不完整的副本。'
    Remove-Item -LiteralPath $dst -Recurse -Force -EA SilentlyContinue
}

# ---- 5. 复制 ----
$files = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)
Write-Host ("复制 {0} 个文件（{1:N1} MB）…" -f $files.Count, (($files | Measure-Object Length -Sum).Sum / 1MB))

$sw = [Diagnostics.Stopwatch]::StartNew()
$n = 0; $bad = 0
$prefix = $src.Length
foreach ($f in $files) {
    $rel = $f.FullName.Substring($prefix).TrimStart('\')
    $out = Join-Path $dst $rel
    $dir = Split-Path -Parent $out
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    try {
        # ReadAllBytes/WriteAllBytes -> 纯 ReadFile/WriteFile，不携带任何属性
        [IO.File]::WriteAllBytes($out, [IO.File]::ReadAllBytes($f.FullName))
        $n++
    } catch {
        $bad++
        Write-Host ("  [失败] {0} -- {1}" -f $rel, $_.Exception.Message) -ForegroundColor Red
    }
    if ($n % 500 -eq 0) { Write-Host ("  {0}/{1}  已用 {2:N0}s" -f $n, $files.Count, $sw.Elapsed.TotalSeconds) }
}
$sw.Stop()

# ---- 6. 校验 ----
$got = @(Get-ChildItem -LiteralPath $dst -Recurse -File -Force)
$sb = ($files | Measure-Object Length -Sum).Sum
$db = ($got   | Measure-Object Length -Sum).Sum
$enc = @($got | Where-Object { $_.Attributes -band [IO.FileAttributes]::Encrypted }).Count

Write-Host ''
Write-Host ("完成: {0} 个文件, {1} 个失败, 用时 {2:N1}s" -f $n, $bad, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
Write-Host '=== 校验 ==='
Write-Host ("  文件数   : {0} -> {1}   {2}" -f $files.Count, $got.Count, $(if ($got.Count -eq $files.Count) { 'MATCH' } else { 'MISMATCH' }))
Write-Host ("  字节数   : {0} -> {1}   {2}" -f $sb, $db, $(if ($sb -eq $db) { 'MATCH' } else { 'MISMATCH' }))
Write-Host ("  加密文件 : {0}   {1}" -f $enc, $(if ($enc -eq 0) { 'CLEAN' } else { '仍带加密属性' }))
Write-Host ("  node.exe : {0}" -f (Test-Path -LiteralPath (Join-Path $dst 'bin\node.exe')))
Write-Host ''
Write-Host '现在可以启动应用了：'
Write-Host ('  Start-Process "shell:AppsFolder\{0}!App"' -f (Get-AppxPackage $PackageName).PackageFamilyName)
